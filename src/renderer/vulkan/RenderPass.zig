//! Wrapper for handling render passes, mirroring `opengl/RenderPass.zig`.
//!
//! STUB: `step` records nothing and draws nothing. A real
//! implementation would either use dynamic rendering
//! (VK_KHR_dynamic_rendering, core in 1.3; v3dv supports it) with
//! vkCmdBeginRendering against the attachment's image view, or a
//! classic VkRenderPass/VkFramebuffer pair, then for each step:
//! bind pipeline, push/update descriptor sets (UBO at set 0 binding 0,
//! SSBOs at set 0 binding 1.., samplers at set 1), bind vertex buffer 0,
//! and vkCmdDraw(vertex_count, instance_count, 0, 0).
const Self = @This();

const std = @import("std");

const vk = @import("vk.zig");

const Sampler = @import("Sampler.zig");
const Target = @import("Target.zig");
const Texture = @import("Texture.zig");
const Pipeline = @import("Pipeline.zig");

const log = std.log.scoped(.vulkan);

/// Options for beginning a render pass.
pub const Options = struct {
    /// Color attachments for this render pass.
    attachments: []const Attachment,

    /// Describes a color attachment.
    pub const Attachment = struct {
        target: union(enum) {
            texture: Texture,
            target: Target,
        },
        clear_color: ?[4]f32 = null,
    };
};

/// Describes a step in a render pass.
pub const Step = struct {
    pipeline: Pipeline,
    uniforms: ?vk.BufferHandle = null,
    buffers: []const ?vk.BufferHandle = &.{},
    textures: []const ?Texture = &.{},
    samplers: []const ?Sampler = &.{},
    draw: Draw,

    /// Describes the draw call for this step.
    pub const Draw = struct {
        type: vk.Primitive,
        vertex_count: usize,
        instance_count: usize = 1,
    };
};

attachments: []const Options.Attachment,

step_number: usize = 0,

/// Begin a render pass.
pub fn begin(opts: Options) Self {
    // STUB: real impl: vkCmdBeginRendering with loadOp = CLEAR when
    // clear_color is set on the first step, LOAD otherwise.
    return .{ .attachments = opts.attachments };
}

/// Add a step to this render pass.
pub fn step(self: *Self, s: Step) void {
    if (s.draw.instance_count == 0) return;
    // STUB: real impl: bind pipeline/descriptors/vertex buffer and
    // vkCmdDraw. Nothing is drawn in the skeleton.
    self.step_number += 1;
}

/// Complete this render pass.
/// This struct can no longer be used after calling this.
pub fn complete(self: *const Self) void {
    // STUB: real impl: vkCmdEndRendering.
    _ = self;
}
