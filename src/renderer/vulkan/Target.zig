//! Render target: an offscreen VkImage whose memory is exported as a
//! dmabuf fd so the GTK apprt can wrap it in a GdkDmabufTexture and
//! composite it (zero-copy on Wayland when GSK passes it through).
//!
//! Allocation strategy:
//!   - Preferred: VK_IMAGE_TILING_DRM_FORMAT_MODIFIER_EXT with an
//!     explicit modifier list of { DRM_FORMAT_MOD_LINEAR }. LINEAR is
//!     chosen deliberately as the universally-importable modifier;
//!     V3D's UIF tiling would avoid the GPU's raster store but GTK/GSK
//!     import compatibility is the experiment's first priority. This
//!     compromise is documented in VULKAN-DMA.md.
//!   - Fallback (no modifier extension): plain VK_IMAGE_TILING_LINEAR
//!     with external-memory export, advertised to GTK as LINEAR.
//!
//! The exported fd lives as long as the target; each presentation dups
//! it for the GdkDmabufTextureBuilder, whose destroy callback closes
//! the dup.
const Self = @This();

const std = @import("std");

const vk = @import("vk.zig");
const c = vk.c;

const log = std.log.scoped(.vulkan);

/// Options for initializing a Target.
pub const Options = struct {
    /// Desired width/height.
    width: usize,
    height: usize,

    /// Whether the backing image should use an sRGB format (linear
    /// blending mode). The dmabuf consumer always treats the bytes as
    /// sRGB-encoded ARGB8888, which is exactly what an _SRGB
    /// attachment stores after encoding, and what the shaders store
    /// manually in gamma mode.
    srgb: bool,
};

image: c.VkImage = null,
memory: c.VkDeviceMemory = null,
view: c.VkImageView = null,

/// The exported dmabuf.
fd: std.posix.fd_t = -1,
stride: u32 = 0,
offset: u32 = 0,
modifier: u64 = vk.DRM_FORMAT_MOD_LINEAR,

/// Current width/height of this target.
width: usize,
height: usize,

srgb: bool = false,

pub fn attachmentFormat(self: *const Self) vk.AttachmentFormat {
    return if (self.srgb) .bgra_srgb else .bgra_unorm;
}

pub fn init(opts: Options) vk.Error!Self {
    const d = vk.dev();
    const width = @max(opts.width, 1);
    const height = @max(opts.height, 1);
    const vkfmt: c.VkFormat = if (opts.srgb)
        c.VK_FORMAT_B8G8R8A8_SRGB
    else
        c.VK_FORMAT_B8G8R8A8_UNORM;

    const usage: c.VkImageUsageFlags =
        c.VK_IMAGE_USAGE_COLOR_ATTACHMENT_BIT | c.VK_IMAGE_USAGE_TRANSFER_SRC_BIT;

    const ext_info = std.mem.zeroInit(c.VkExternalMemoryImageCreateInfo, .{
        .sType = c.VK_STRUCTURE_TYPE_EXTERNAL_MEMORY_IMAGE_CREATE_INFO,
        .handleTypes = c.VK_EXTERNAL_MEMORY_HANDLE_TYPE_DMA_BUF_BIT_EXT,
    });

    var image: c.VkImage = null;
    var used_modifier_tiling = false;

    if (d.has_modifiers) {
        const modifiers = [_]u64{vk.DRM_FORMAT_MOD_LINEAR};
        const mod_list = std.mem.zeroInit(c.VkImageDrmFormatModifierListCreateInfoEXT, .{
            .sType = c.VK_STRUCTURE_TYPE_IMAGE_DRM_FORMAT_MODIFIER_LIST_CREATE_INFO_EXT,
            .pNext = &ext_info,
            .drmFormatModifierCount = modifiers.len,
            .pDrmFormatModifiers = &modifiers,
        });
        const ici = std.mem.zeroInit(c.VkImageCreateInfo, .{
            .sType = c.VK_STRUCTURE_TYPE_IMAGE_CREATE_INFO,
            .pNext = &mod_list,
            .imageType = c.VK_IMAGE_TYPE_2D,
            .format = vkfmt,
            .extent = c.VkExtent3D{
                .width = @intCast(width),
                .height = @intCast(height),
                .depth = 1,
            },
            .mipLevels = 1,
            .arrayLayers = 1,
            .samples = c.VK_SAMPLE_COUNT_1_BIT,
            .tiling = c.VK_IMAGE_TILING_DRM_FORMAT_MODIFIER_EXT,
            .usage = usage,
            .sharingMode = c.VK_SHARING_MODE_EXCLUSIVE,
            .initialLayout = c.VK_IMAGE_LAYOUT_UNDEFINED,
        });
        const r = d.vk.vkCreateImage(d.device, &ici, null, &image);
        if (r == c.VK_SUCCESS) {
            used_modifier_tiling = true;
        } else {
            log.warn(
                "modifier-tiled target creation failed ({d}); trying LINEAR tiling",
                .{r},
            );
        }
    }

    if (image == null) {
        const ici = std.mem.zeroInit(c.VkImageCreateInfo, .{
            .sType = c.VK_STRUCTURE_TYPE_IMAGE_CREATE_INFO,
            .pNext = &ext_info,
            .imageType = c.VK_IMAGE_TYPE_2D,
            .format = vkfmt,
            .extent = c.VkExtent3D{
                .width = @intCast(width),
                .height = @intCast(height),
                .depth = 1,
            },
            .mipLevels = 1,
            .arrayLayers = 1,
            .samples = c.VK_SAMPLE_COUNT_1_BIT,
            .tiling = c.VK_IMAGE_TILING_LINEAR,
            .usage = usage,
            .sharingMode = c.VK_SHARING_MODE_EXCLUSIVE,
            .initialLayout = c.VK_IMAGE_LAYOUT_UNDEFINED,
        });
        try vk.check(d.vk.vkCreateImage(d.device, &ici, null, &image));
    }
    errdefer d.vk.vkDestroyImage(d.device, image, null);

    // Memory: exportable, dedicated.
    var reqs: c.VkMemoryRequirements = undefined;
    d.vk.vkGetImageMemoryRequirements(d.device, image, &reqs);
    const mem_type = d.findMemoryType(
        reqs.memoryTypeBits,
        c.VK_MEMORY_PROPERTY_DEVICE_LOCAL_BIT,
    ) orelse d.findMemoryType(reqs.memoryTypeBits, 0) orelse
        return error.VulkanFailed;

    const dedicated = std.mem.zeroInit(c.VkMemoryDedicatedAllocateInfo, .{
        .sType = c.VK_STRUCTURE_TYPE_MEMORY_DEDICATED_ALLOCATE_INFO,
        .image = image,
    });
    const export_info = std.mem.zeroInit(c.VkExportMemoryAllocateInfo, .{
        .sType = c.VK_STRUCTURE_TYPE_EXPORT_MEMORY_ALLOCATE_INFO,
        .pNext = &dedicated,
        .handleTypes = c.VK_EXTERNAL_MEMORY_HANDLE_TYPE_DMA_BUF_BIT_EXT,
    });
    const mai = std.mem.zeroInit(c.VkMemoryAllocateInfo, .{
        .sType = c.VK_STRUCTURE_TYPE_MEMORY_ALLOCATE_INFO,
        .pNext = &export_info,
        .allocationSize = reqs.size,
        .memoryTypeIndex = mem_type,
    });
    var memory: c.VkDeviceMemory = null;
    try vk.check(d.vk.vkAllocateMemory(d.device, &mai, null, &memory));
    errdefer d.vk.vkFreeMemory(d.device, memory, null);
    try vk.check(d.vk.vkBindImageMemory(d.device, image, memory, 0));

    // Export the dmabuf fd.
    const gfi = std.mem.zeroInit(c.VkMemoryGetFdInfoKHR, .{
        .sType = c.VK_STRUCTURE_TYPE_MEMORY_GET_FD_INFO_KHR,
        .memory = memory,
        .handleType = c.VK_EXTERNAL_MEMORY_HANDLE_TYPE_DMA_BUF_BIT_EXT,
    });
    var fd: c_int = -1;
    try vk.check(d.ext.vkGetMemoryFdKHR.?(d.device, &gfi, &fd));
    errdefer std.posix.close(fd);

    // Determine the actual modifier and plane layout.
    var modifier: u64 = vk.DRM_FORMAT_MOD_LINEAR;
    var aspect: c.VkImageAspectFlags = c.VK_IMAGE_ASPECT_COLOR_BIT;
    if (used_modifier_tiling) {
        if (d.ext.vkGetImageDrmFormatModifierPropertiesEXT) |getMod| {
            var mod_props = std.mem.zeroInit(c.VkImageDrmFormatModifierPropertiesEXT, .{
                .sType = c.VK_STRUCTURE_TYPE_IMAGE_DRM_FORMAT_MODIFIER_PROPERTIES_EXT,
            });
            try vk.check(getMod(d.device, image, &mod_props));
            modifier = mod_props.drmFormatModifier;
        }
        aspect = c.VK_IMAGE_ASPECT_MEMORY_PLANE_0_BIT_EXT;
    }
    const sub = c.VkImageSubresource{
        .aspectMask = aspect,
        .mipLevel = 0,
        .arrayLayer = 0,
    };
    var layout: c.VkSubresourceLayout = undefined;
    d.vk.vkGetImageSubresourceLayout(d.device, image, &sub, &layout);

    // View for rendering.
    const vci = std.mem.zeroInit(c.VkImageViewCreateInfo, .{
        .sType = c.VK_STRUCTURE_TYPE_IMAGE_VIEW_CREATE_INFO,
        .image = image,
        .viewType = c.VK_IMAGE_VIEW_TYPE_2D,
        .format = vkfmt,
        .subresourceRange = c.VkImageSubresourceRange{
            .aspectMask = c.VK_IMAGE_ASPECT_COLOR_BIT,
            .baseMipLevel = 0,
            .levelCount = 1,
            .baseArrayLayer = 0,
            .layerCount = 1,
        },
    });
    var view: c.VkImageView = null;
    try vk.check(d.vk.vkCreateImageView(d.device, &vci, null, &view));
    errdefer d.vk.vkDestroyImageView(d.device, view, null);

    log.debug(
        "target created {d}x{d} srgb={} modifier=0x{x} stride={d} offset={d} fd={d}",
        .{ width, height, opts.srgb, modifier, layout.rowPitch, layout.offset, fd },
    );

    return .{
        .image = image,
        .memory = memory,
        .view = view,
        .fd = fd,
        .stride = @intCast(layout.rowPitch),
        .offset = @intCast(layout.offset),
        .modifier = modifier,
        .width = opts.width,
        .height = opts.height,
        .srgb = opts.srgb,
    };
}

pub fn deinit(self: *Self) void {
    if (self.image != null) {
        const d = vk.dev();
        // The compositor may still be scanning out this buffer via the
        // GdkTexture's dup'd fd; freeing our memory only drops our
        // reference on the underlying dma-buf.
        _ = d.vk.vkDeviceWaitIdle(d.device);
        d.vk.vkDestroyImageView(d.device, self.view, null);
        d.vk.vkDestroyImage(d.device, self.image, null);
        d.vk.vkFreeMemory(d.device, self.memory, null);
        std.posix.close(self.fd);
    }
    self.* = undefined;
}
