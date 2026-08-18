//! Represents a render target.
//!
//! For the Vulkan backend this will be an offscreen VkImage
//! (VK_IMAGE_USAGE_COLOR_ATTACHMENT_BIT | TRANSFER_SRC / exportable
//! memory for the dmabuf presentation path). See ANALYSIS.md section 4.
//!
//! STUB: no VkImage is created; only the dimensions are tracked so that
//! generic.zig's resize logic compiles and behaves consistently.
const Self = @This();

const std = @import("std");

const vk = @import("vk.zig");

const log = std.log.scoped(.vulkan);

/// Options for initializing a Target.
pub const Options = struct {
    /// Desired width
    width: usize,
    /// Desired height
    height: usize,

    /// Whether the backing image should use an sRGB format
    /// (linear blending mode). Mirrors the OpenGL backend's
    /// internal_format selection.
    srgb: bool,
};

/// Placeholder for the underlying VkImage.
image: vk.ImageHandle = .{},

/// Current width of this target.
width: usize,
/// Current height of this target.
height: usize,

pub fn init(opts: Options) error{}!Self {
    // STUB: a real implementation allocates a VkImage + memory here
    // (exportable as dmabuf for presentation) and an image view.
    return .{
        .width = opts.width,
        .height = opts.height,
    };
}

pub fn deinit(self: *Self) void {
    // STUB: a real implementation destroys the image/view/memory here.
    self.* = undefined;
}
