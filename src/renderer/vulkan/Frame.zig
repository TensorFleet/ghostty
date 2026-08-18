//! Wrapper for handling frames, mirroring `opengl/Frame.zig`.
//!
//! STUB: no command buffer is recorded or submitted. A real
//! implementation would allocate/reset a VkCommandBuffer here, pass it
//! to the render passes, submit it on `complete` with a fence (or
//! timeline semaphore), and report health from the submit/wait result.
//! With `swap_chain_count > 1` the wait moves off-thread (like Metal's
//! completion handler) and `frameCompleted` is called asynchronously.
const Self = @This();

const std = @import("std");

const Renderer = @import("../generic.zig").Renderer(Vulkan);
const Vulkan = @import("../Vulkan.zig");
const Target = @import("Target.zig");
const RenderPass = @import("RenderPass.zig");

const Health = @import("../../renderer.zig").Health;

const log = std.log.scoped(.vulkan);

/// Options for beginning a frame.
pub const Options = struct {};

renderer: *Renderer,
target: *Target,

/// Begin encoding a frame.
pub fn begin(
    opts: Options,
    /// Once the frame has been completed, the `frameCompleted` method
    /// on the renderer is called with the health status of the frame.
    renderer: *Renderer,
    /// The target is presented via the provided renderer's API when completed.
    target: *Target,
) error{}!Self {
    _ = opts;
    return .{
        .renderer = renderer,
        .target = target,
    };
}

/// Add a render pass to this frame with the provided attachments.
pub inline fn renderPass(
    self: *const Self,
    attachments: []const RenderPass.Options.Attachment,
) RenderPass {
    _ = self;
    return RenderPass.begin(.{ .attachments = attachments });
}

/// Complete this frame and present the target.
///
/// If `sync` is true, this will block until the frame is presented.
pub fn complete(self: *const Self, sync: bool) void {
    _ = sync;

    // STUB: real impl: end + submit the command buffer, wait (sync) or
    // arrange async completion, then present the target (dmabuf ->
    // GdkTexture / EGLImage path, see ANALYSIS.md section 4) and
    // derive health from VkResult.
    self.renderer.api.present(self.target.*) catch |err| {
        log.err("failed to present render target: err={}", .{err});
    };

    // IMPORTANT: frameCompleted must always be called exactly once per
    // begun frame or the generic renderer's swap-chain semaphore leaks
    // and rendering deadlocks.
    self.renderer.frameCompleted(.healthy);
}
