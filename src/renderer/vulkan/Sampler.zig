//! Sampler abstraction, mirroring `opengl/Sampler.zig`.
//!
//! STUB: no VkSampler is created.
const Self = @This();

const std = @import("std");

const vk = @import("vk.zig");

const Texture = @import("Texture.zig");

const log = std.log.scoped(.vulkan);

/// Options for initializing a sampler; maps to VkSamplerCreateInfo.
pub const Options = struct {
    min_filter: Texture.Filter,
    mag_filter: Texture.Filter,
    wrap_s: Texture.Wrap,
    wrap_t: Texture.Wrap,
};

/// Placeholder for the underlying VkSampler.
sampler: vk.SamplerHandle,

pub const Error = error{
    /// A Vulkan API call failed.
    VulkanFailed,
};

pub fn init(opts: Options) Error!Self {
    // STUB: real impl: vkCreateSampler.
    _ = opts;
    return .{ .sampler = .{} };
}

pub fn deinit(self: Self) void {
    // STUB: real impl: vkDestroySampler.
    _ = self;
}
