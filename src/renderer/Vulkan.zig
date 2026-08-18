//! Graphics API wrapper for Vulkan (SKELETON / feasibility prototype).
//!
//! This implements the full GraphicsAPI contract consumed by
//! `renderer/generic.zig` (see the interface documentation there and in
//! `OpenGL.zig` / `Metal.zig`), selected with `-Drenderer=vulkan`.
//!
//! WHAT IS REAL:
//!   - The type surface: every type/method generic.zig requires exists
//!     with the correct signature, and `GenericRenderer(Vulkan)`
//!     compiles as the app's renderer.
//!   - Shader translation: ghostty's GLSL shaders ported to
//!     Vulkan-dialect GLSL and compiled to SPIR-V, embedded and
//!     magic-checked at comptime + pipeline init
//!     (see vulkan/shaders.zig, vulkan/Pipeline.zig).
//!
//! WHAT IS STUBBED (every stub is marked at its definition):
//!   - No VkInstance/VkDevice is created; vulkan/vk.zig contains
//!     placeholder handles, not real bindings; nothing links libvulkan.
//!   - Buffers/textures/samplers track metadata but own no GPU memory;
//!     uploads are dropped.
//!   - RenderPass.step records nothing; Frame.complete submits nothing
//!     and always reports `.healthy`.
//!   - present() is a no-op: the dmabuf -> GTK presentation path
//!     (ANALYSIS.md section 4, option A) is design-only.
//!   - surfaceSize() returns the size captured at init and never
//!     observes resizes (real impl: tracked via apprt resize events /
//!     swapchain-equivalent recreation).
//!   - Custom (shadertoy) shaders are ignored with a warning.
pub const Vulkan = @This();

const std = @import("std");
const Allocator = std.mem.Allocator;
const builtin = @import("builtin");
const shadertoy = @import("shadertoy.zig");
const apprt = @import("../apprt.zig");
const font = @import("../font/main.zig");
const configpkg = @import("../config.zig");
const rendererpkg = @import("../renderer.zig");
const Renderer = rendererpkg.GenericRenderer(Vulkan);

pub const GraphicsAPI = Vulkan;
pub const Target = @import("vulkan/Target.zig");
pub const Frame = @import("vulkan/Frame.zig");
pub const RenderPass = @import("vulkan/RenderPass.zig");
pub const Pipeline = @import("vulkan/Pipeline.zig");
const bufferpkg = @import("vulkan/buffer.zig");
pub const Buffer = bufferpkg.Buffer;
pub const Sampler = @import("vulkan/Sampler.zig");
pub const Texture = @import("vulkan/Texture.zig");
pub const shaders = @import("vulkan/shaders.zig");

/// Custom shaders would be cross-compiled to GLSL for now; a real
/// backend adds a `.spirv` arm to `shadertoy.Target` and consumes
/// shadertoy.zig's SPIR-V intermediate directly (it already exists).
pub const custom_shader_target: shadertoy.Target = .glsl;

/// Vulkan's fragcoord origin is top-left (+Y down), like Metal.
pub const custom_shader_y_is_down = true;

/// Frames in flight. The skeleton uses 1 (synchronous, like the GL
/// backend). A real implementation would use 2-3 with per-frame
/// command buffers + timeline semaphore, like the Metal backend's
/// triple buffering (the generic renderer supports this via
/// `swap_chain_count` already).
pub const swap_chain_count = 1;

const log = std.log.scoped(.vulkan);

alloc: Allocator,

/// Alpha blending mode (written back by generic.zig on config change).
blending: configpkg.Config.AlphaBlending,

/// STUB: size captured at init; a real implementation derives this
/// from the current surface/swapchain extent.
size: struct { width: u32, height: u32 },

/// The most recently presented target, in case we need to present it again.
last_target: ?Target = null,

pub fn init(alloc: Allocator, opts: rendererpkg.Options) error{}!Vulkan {
    // STUB: real impl: create VkInstance (via dlopen'd loader),
    // pick a physical device, create device + graphics queue,
    // command pool, descriptor pool, pipeline cache.
    return .{
        .alloc = alloc,
        .blending = opts.config.blending,
        .size = .{
            .width = opts.size.screen.width,
            .height = opts.size.screen.height,
        },
    };
}

pub fn deinit(self: *Vulkan) void {
    // STUB: real impl: vkDeviceWaitIdle + destroy all device objects.
    self.* = undefined;
}

/// This is called early right after surface creation.
pub fn surfaceInit(surface: *apprt.Surface) !void {
    _ = surface;
    // Nothing to do: Vulkan needs no context made current. The real
    // implementation would validate Vulkan availability here so the
    // apprt can show its error UI early if the ICD is missing.
    log.info("vulkan skeleton surfaceInit (no-op)", .{});
}

/// This is called just prior to spinning up the renderer thread for
/// final main thread setup requirements.
pub fn finalizeSurfaceInit(self: *const Vulkan, surface: *apprt.Surface) !void {
    _ = self;
    _ = surface;
    // Real impl (presentation option A1): capture the GdkSurface /
    // widget the dmabuf textures will be attached to.
}

/// Callback called by renderer.Thread when it begins.
pub fn threadEnter(self: *const Vulkan, surface: *apprt.Surface) !void {
    _ = self;
    _ = surface;
    // Unlike GL, Vulkan work may happen fully on the renderer thread;
    // nothing to set up here.
}

/// Callback called by renderer.Thread when it exits.
pub fn threadExit(self: *const Vulkan) void {
    _ = self;
}

/// Called by the GTK apprt when the widget is realized.
pub fn displayRealized(self: *const Vulkan) void {
    _ = self;
    // STUB: real impl: (re)create presentation resources.
}

/// Called by the GTK apprt when the widget is unrealized.
pub fn displayUnrealized(self: *const Vulkan) void {
    _ = self;
    // STUB: real impl: release presentation resources.
}

/// Actions taken before doing anything in `drawFrame`.
pub fn drawFrameStart(self: *Vulkan) void {
    _ = self;
}

/// Actions taken after `drawFrame` is done.
pub fn drawFrameEnd(self: *Vulkan) void {
    _ = self;
}

pub fn initShaders(
    self: *const Vulkan,
    alloc: Allocator,
    custom_shaders: []const [:0]const u8,
) !shaders.Shaders {
    _ = alloc;
    return try shaders.Shaders.init(
        self.alloc,
        custom_shaders,
    );
}

/// Get the current size of the runtime surface.
pub fn surfaceSize(self: *const Vulkan) !struct { width: u32, height: u32 } {
    // STUB: returns the init-time size forever; see field doc.
    return .{ .width = self.size.width, .height = self.size.height };
}

/// Initialize a new render target which can be presented by this API.
pub fn initTarget(self: *const Vulkan, width: usize, height: usize) !Target {
    return Target.init(.{
        .width = width,
        .height = height,
        .srgb = self.blending.isLinear(),
    });
}

/// Present the provided target.
pub fn present(self: *Vulkan, target: Target) !void {
    // STUB: real impl (ANALYSIS.md section 4, option A): export the
    // target image as a dmabuf and hand it to the GTK main thread
    // (GdkDmabufTextureBuilder, or EGLImage import into the existing
    // GLArea), with a sync-file fence for correctness.
    self.last_target = target;
}

/// Present the last presented target again.
pub fn presentLastTarget(self: *Vulkan) !void {
    if (self.last_target) |target| try self.present(target);
}

/// Returns the options to use when constructing buffers.
pub inline fn bufferOptions(self: Vulkan) bufferpkg.Options {
    _ = self;
    return .{ .usage = .vertex };
}

pub inline fn instanceBufferOptions(self: Vulkan) bufferpkg.Options {
    _ = self;
    return .{ .usage = .vertex };
}

pub inline fn uniformBufferOptions(self: Vulkan) bufferpkg.Options {
    _ = self;
    return .{ .usage = .uniform };
}

/// Cell text (fg) instances are read as vertex data; bg cells are
/// read from a storage buffer in the shaders.
pub inline fn fgBufferOptions(self: Vulkan) bufferpkg.Options {
    _ = self;
    return .{ .usage = .vertex };
}

pub inline fn bgBufferOptions(self: Vulkan) bufferpkg.Options {
    _ = self;
    return .{ .usage = .storage };
}

pub inline fn imageBufferOptions(self: Vulkan) bufferpkg.Options {
    _ = self;
    return .{ .usage = .vertex };
}

pub inline fn bgImageBufferOptions(self: Vulkan) bufferpkg.Options {
    _ = self;
    return .{ .usage = .vertex };
}

/// Returns the options to use when constructing textures.
pub inline fn textureOptions(self: Vulkan) Texture.Options {
    return .{
        .format = .rgba,
        .srgb = self.blending.isLinear(),
        .min_filter = .linear,
        .mag_filter = .linear,
        .wrap_s = .clamp_to_edge,
        .wrap_t = .clamp_to_edge,
    };
}

/// Returns the options to use when constructing samplers.
pub inline fn samplerOptions(self: Vulkan) Sampler.Options {
    _ = self;
    return .{
        .min_filter = .linear,
        .mag_filter = .linear,
        .wrap_s = .clamp_to_edge,
        .wrap_t = .clamp_to_edge,
    };
}

/// Pixel format for image texture options.
pub const ImageTextureFormat = enum {
    /// 1 byte per pixel grayscale.
    gray,
    /// 4 bytes per pixel RGBA.
    rgba,
    /// 4 bytes per pixel BGRA.
    bgra,

    fn toTextureFormat(self: ImageTextureFormat) Texture.Format {
        return switch (self) {
            .gray => .gray,
            .rgba => .rgba,
            .bgra => .bgra,
        };
    }
};

/// Returns the options to use when constructing textures for images.
pub inline fn imageTextureOptions(
    self: Vulkan,
    format: ImageTextureFormat,
    srgb: bool,
) Texture.Options {
    _ = self;
    return .{
        .format = format.toTextureFormat(),
        .srgb = srgb,
        .min_filter = .linear,
        .mag_filter = .linear,
        .wrap_s = .clamp_to_edge,
        .wrap_t = .clamp_to_edge,
    };
}

/// Initializes a Texture suitable for the provided font atlas.
///
/// NOTE: the GL backend uses GL_TEXTURE_RECTANGLE here; Vulkan has no
/// rectangle textures, so the ported cell_text shaders use texelFetch
/// on a regular image, preserving pixel-coordinate addressing.
pub fn initAtlasTexture(
    self: *const Vulkan,
    atlas: *const font.Atlas,
) Texture.Error!Texture {
    _ = self;
    const format: Texture.Format, const srgb: bool = switch (atlas.format) {
        .grayscale => .{ .gray, false },
        .bgra => .{ .bgra, true },
        else => @panic("unsupported atlas format for Vulkan texture"),
    };

    return try Texture.init(
        .{
            .format = format,
            .srgb = srgb,
            .min_filter = .nearest,
            .mag_filter = .nearest,
            .wrap_s = .clamp_to_edge,
            .wrap_t = .clamp_to_edge,
        },
        atlas.size,
        atlas.size,
        null,
    );
}

/// Begin a frame.
pub inline fn beginFrame(
    self: *const Vulkan,
    /// Once the frame has been completed, the `frameCompleted` method
    /// on the renderer is called with the health status of the frame.
    renderer: *Renderer,
    /// The target is presented via the provided renderer's API when completed.
    target: *Target,
) !Frame {
    _ = self;
    return try Frame.begin(.{}, renderer, target);
}
