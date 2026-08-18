//! Minimal Vulkan handle placeholders for the skeleton backend.
//!
//! HONESTY NOTE (STUB): This file intentionally does NOT bind the real
//! Vulkan API. Nothing here calls into libvulkan and nothing is linked
//! against it. These are typed placeholder handles so that the rest of
//! the backend skeleton has concrete types to pass around, matching the
//! role `gl.Buffer`/`gl.Texture` play for the OpenGL backend.
//!
//! A real implementation would replace this file with a Vulkan binding
//! (e.g. generated from vk.xml, or a thin extern layer over
//! vulkan-headers loaded via vkGetInstanceProcAddr after dlopening
//! libvulkan.so.1 so that non-Vulkan systems can still run the binary).

/// Placeholder for VkBuffer + its VkDeviceMemory/allocation.
pub const BufferHandle = struct {
    handle: u64 = 0,
};

/// Placeholder for VkImage + VkImageView + allocation.
pub const ImageHandle = struct {
    handle: u64 = 0,
};

/// Placeholder for VkSampler.
pub const SamplerHandle = struct {
    handle: u64 = 0,
};

/// Placeholder for VkPipeline + VkPipelineLayout.
pub const PipelineHandle = struct {
    handle: u64 = 0,
};

/// Draw primitive topology (mirrors the subset of gl.Primitive that
/// generic.zig actually uses; maps to VkPrimitiveTopology).
pub const Primitive = enum {
    point,
    line,
    line_strip,
    triangle,
    triangle_strip,
};
