//! Represents a render target.
//!
//! On desktop OpenGL this is a renderbuffer-backed framebuffer, which is
//! presented by blitting to the default framebuffer.
//!
//! On OpenGL ES the target is texture-backed instead: ES has no
//! GL_FRAMEBUFFER_SRGB toggle, so a raw (non-converting) blit of an sRGB
//! target is impossible — glBlitFramebuffer would decode the sRGB values
//! to linear when writing to the (non-sRGB) default framebuffer. Instead
//! we present by drawing a fullscreen triangle that samples the target
//! texture and re-encodes manually (see OpenGL.zig), which requires the
//! color attachment to be sampleable.
const Self = @This();

const std = @import("std");
const Allocator = std.mem.Allocator;
const gl = @import("opengl");

const log = std.log.scoped(.opengl);

/// Options for initializing a Target
pub const Options = struct {
    /// Desired width
    width: usize,
    /// Desired height
    height: usize,

    /// Internal format for the color attachment.
    internal_format: gl.Texture.InternalFormat,
};

/// The backing storage for the color attachment.
pub const Backing = union(enum) {
    /// Desktop OpenGL: a renderbuffer, presented by blitting.
    renderbuffer: gl.Renderbuffer,
    /// OpenGL ES: a texture, presented by sampling from a draw.
    texture: gl.Texture,
};

/// The underlying `gl.Framebuffer` instance.
framebuffer: gl.Framebuffer,

/// The color attachment backing this framebuffer.
backing: Backing,

/// Whether the color attachment has an sRGB internal format, in which
/// case ES presentation needs to re-encode sampled values (see above).
srgb: bool,

/// Current width of this target.
width: usize,
/// Current height of this target.
height: usize,

pub fn init(opts: Options) !Self {
    const backing: Backing = switch (gl.glad.api) {
        .gl => backing: {
            const rbo = try gl.Renderbuffer.create();
            const bound_rbo = try rbo.bind();
            defer bound_rbo.unbind();
            try bound_rbo.storage(
                opts.internal_format,
                @intCast(opts.width),
                @intCast(opts.height),
            );
            break :backing .{ .renderbuffer = rbo };
        },

        .gles => backing: {
            const tex = try gl.Texture.create();
            const texbind = try tex.bind(.@"2D");
            defer texbind.unbind();
            try texbind.parameter(.WrapS, @as(gl.c.GLint, gl.c.GL_CLAMP_TO_EDGE));
            try texbind.parameter(.WrapT, @as(gl.c.GLint, gl.c.GL_CLAMP_TO_EDGE));
            try texbind.parameter(.MinFilter, @as(gl.c.GLint, gl.c.GL_NEAREST));
            try texbind.parameter(.MagFilter, @as(gl.c.GLint, gl.c.GL_NEAREST));
            try texbind.image2D(
                0,
                opts.internal_format,
                @intCast(opts.width),
                @intCast(opts.height),
                .rgba,
                .UnsignedByte,
                null,
            );
            break :backing .{ .texture = tex };
        },
    };

    const fbo = try gl.Framebuffer.create();
    const bound_fbo = try fbo.bind(.framebuffer);
    defer bound_fbo.unbind();
    switch (backing) {
        .renderbuffer => |rbo| try bound_fbo.renderbuffer(.color0, rbo),
        .texture => |tex| try bound_fbo.texture2D(.color0, .@"2D", tex, 0),
    }

    return .{
        .framebuffer = fbo,
        .backing = backing,
        .srgb = opts.internal_format == .srgba,
        .width = opts.width,
        .height = opts.height,
    };
}

pub fn deinit(self: *Self) void {
    self.framebuffer.destroy();
    switch (self.backing) {
        .renderbuffer => |rbo| rbo.destroy(),
        .texture => |tex| tex.destroy(),
    }
}
