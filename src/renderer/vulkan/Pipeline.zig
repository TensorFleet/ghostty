//! Render pipeline abstraction, mirroring `opengl/Pipeline.zig`.
//!
//! Unlike the GL backend (which compiles GLSL source at runtime), this
//! backend consumes precompiled SPIR-V modules (see
//! `shaders/vulkan/compiled/*.spv`, built by skeleton/build-shaders.sh
//! with glslc targeting Vulkan 1.2 — v3dv on the Pi 5 is conformant
//! Vulkan 1.2/1.3).
//!
//! STUB: the SPIR-V is validated (magic number, word alignment) but no
//! VkShaderModule / VkPipeline is created. A real implementation
//! creates here:
//!  - vkCreateShaderModule x2
//!  - a VkPipelineLayout from the descriptor set layouts
//!    (set 0: UBO + SSBO, set 1: combined image samplers; see
//!    shaders/vulkan/common.glsl)
//!  - a VkGraphicsPipeline with vertex input state derived from
//!    `VertexAttributes` via the same comptime reflection the GL
//!    backend uses in `autoAttribute` (field type -> VkFormat,
//!    offset -> @offsetOf, step_fn -> VkVertexInputRate)
//!  - dynamic viewport/scissor, premultiplied-alpha blending
//!    (ONE, ONE_MINUS_SRC_ALPHA) when blending_enabled.
const Self = @This();

const std = @import("std");

const vk = @import("vk.zig");

const log = std.log.scoped(.vulkan);

/// Options for initializing a render pipeline.
pub const Options = struct {
    /// SPIR-V binary of the vertex stage.
    vertex_spv: []const u8,
    /// SPIR-V binary of the fragment stage.
    fragment_spv: []const u8,

    /// Vertex step function
    step_fn: StepFunction = .per_vertex,

    /// Whether to enable blending.
    blending_enabled: bool = true,

    pub const StepFunction = enum {
        constant,
        per_vertex,
        per_instance,
    };
};

pub const Error = error{
    /// The provided shader binary is not valid SPIR-V.
    InvalidSpirv,
};

/// Placeholder for VkPipeline + VkPipelineLayout.
pipeline: vk.PipelineHandle = .{},

/// The SPIR-V modules this pipeline was built from. Kept so the real
/// implementation can defer VkPipeline creation (e.g. to first use,
/// or for pipeline-cache warmup).
vertex_spv: []const u8,
fragment_spv: []const u8,

/// Instance/vertex stride derived from the vertex attributes struct.
stride: usize,

/// Vertex input rate.
step_fn: Options.StepFunction,

blending_enabled: bool,

pub fn init(comptime VertexAttributes: ?type, opts: Options) Error!Self {
    // This is the one REAL piece of validation in the skeleton: both
    // stages must be valid SPIR-V modules. (The blobs are compiled
    // from the ported Vulkan-dialect GLSL at build-prep time and
    // embedded via @embedFile in shaders.zig.)
    try validateSpirv(opts.vertex_spv);
    try validateSpirv(opts.fragment_spv);

    return .{
        .vertex_spv = opts.vertex_spv,
        .fragment_spv = opts.fragment_spv,
        .stride = if (VertexAttributes) |VA| @sizeOf(VA) else 0,
        .step_fn = opts.step_fn,
        .blending_enabled = opts.blending_enabled,
    };
}

pub fn deinit(self: *const Self) void {
    // STUB: real impl: vkDestroyPipeline + vkDestroyPipelineLayout +
    // vkDestroyShaderModule.
    _ = self;
}

/// Validate that the provided bytes look like a SPIR-V module:
/// 4-byte aligned length and the SPIR-V magic number 0x07230203.
fn validateSpirv(bytes: []const u8) Error!void {
    if (bytes.len < 20 or bytes.len % 4 != 0) return error.InvalidSpirv;
    const magic = std.mem.readInt(u32, bytes[0..4], .little);
    if (magic != 0x0723_0203) return error.InvalidSpirv;
}

test "spirv validation rejects garbage" {
    try std.testing.expectError(
        error.InvalidSpirv,
        validateSpirv("not spirv at all!"),
    );
}
