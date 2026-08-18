//! GPU texture abstraction, mirroring `opengl/Texture.zig`.
//!
//! STUB: no VkImage is created; dimensions/format are tracked so that
//! generic.zig's atlas-resize logic (`syncAtlasTexture`) compiles.
//!
//! Real-implementation notes:
//! - The GL backend uses GL_TEXTURE_RECTANGLE for the font atlases and
//!   the shaders sample with pixel coordinates. Vulkan has no rectangle
//!   textures; the ported shaders (shaders/vulkan/) use texelFetch on a
//!   regular sampled image instead, preserving pixel-coordinate
//!   semantics with nearest filtering.
//! - Uploads (`init` with data, `replaceRegion`) require a staging
//!   buffer + vkCmdCopyBufferToImage + layout transitions; ghostty
//!   calls these from the renderer thread which is fine in Vulkan
//!   (no context-current restriction) but requires a transfer command
//!   pool + queue submission and fencing.
const Self = @This();

const std = @import("std");

const vk = @import("vk.zig");

const log = std.log.scoped(.vulkan);

/// Pixel data format; maps to VkFormat together with `srgb`.
pub const Format = enum {
    /// 1 byte per pixel grayscale (VK_FORMAT_R8_UNORM).
    gray,
    /// 4 bytes per pixel RGBA (VK_FORMAT_R8G8B8A8_UNORM / _SRGB).
    rgba,
    /// 4 bytes per pixel BGRA (VK_FORMAT_B8G8R8A8_UNORM / _SRGB).
    bgra,
};

pub const Filter = enum { nearest, linear };
pub const Wrap = enum { clamp_to_edge, repeat };

/// Options for initializing a texture.
pub const Options = struct {
    format: Format,
    /// Use an sRGB VkFormat variant (shader reads linearize).
    srgb: bool,
    min_filter: Filter,
    mag_filter: Filter,
    wrap_s: Wrap,
    wrap_t: Wrap,
};

/// Placeholder for the underlying VkImage + view.
texture: vk.ImageHandle,

/// The width of this texture.
width: usize,
/// The height of this texture.
height: usize,

/// Format for this texture.
format: Format,

pub const Error = error{
    /// A Vulkan API call failed.
    VulkanFailed,
};

/// Initialize a texture, optionally uploading initial data.
pub fn init(
    opts: Options,
    width: usize,
    height: usize,
    data: ?[]const u8,
) Error!Self {
    // STUB: real impl: vkCreateImage + memory + view (+ staging upload
    // when data != null).
    _ = data;
    return .{
        .texture = .{},
        .width = width,
        .height = height,
        .format = opts.format,
    };
}

pub fn deinit(self: Self) void {
    // STUB: real impl: destroy image/view/memory.
    _ = self;
}

/// Replace a region of the texture with the provided data.
///
/// Does NOT check the dimensions of the data to ensure correctness.
pub fn replaceRegion(
    self: Self,
    x: usize,
    y: usize,
    width: usize,
    height: usize,
    data: []const u8,
) Error!void {
    // STUB: real impl: staging buffer + vkCmdCopyBufferToImage with
    // appropriate image layout transitions.
    _ = self;
    _ = x;
    _ = y;
    _ = width;
    _ = height;
    _ = data;
}
