const std = @import("std");
const c = @import("c.zig").c;

pub const Context = c.GladGLContext;

/// The client API of the current context. Glad's version parsing strips
/// the "OpenGL ES " prefix from GL_VERSION, so an OpenGL ES context loads
/// successfully and reports e.g. 3.1; we detect and record which API the
/// context actually implements so callers can adapt (shader dialect,
/// desktop-only entry points, etc.).
pub const Api = enum { gl, gles };

/// The API of the most recently loaded context. Like `context`, this is
/// threadlocal state set by `load`.
pub threadlocal var api: Api = .gl;

/// This is the current context. Set this var manually prior to calling
/// any of this package's functions. I know its nasty to have a global but
/// this makes it match OpenGL API styles where it also operates on a
/// threadlocal global.
pub threadlocal var context: Context = undefined;

/// Initialize Glad. This is guaranteed to succeed if no errors are returned.
/// The getProcAddress param is an anytype so that we can accept multiple
/// forms of the function depending on what we're interfacing with.
pub fn load(getProcAddress: anytype) !c_int {
    const GlProc = *const fn () callconv(.c) void;
    const GlfwFn = *const fn ([*:0]const u8) callconv(.c) ?GlProc;

    const res = switch (@TypeOf(getProcAddress)) {
        // glfw
        GlfwFn => c.gladLoadGLContext(&context, @ptrCast(getProcAddress)),

        // null proc address means that we are just loading the globally
        // pointed gl functions
        @TypeOf(null) => c.gladLoaderLoadGLContext(&context),

        // try as-is. If this introduces a compiler error, then add a new case.
        else => c.gladLoadGLContext(&context, @ptrCast(getProcAddress)),
    };
    if (res == 0) return error.GLInitFailed;

    // Determine which client API the context implements. Glad has already
    // loaded GetString for us; GL_VERSION is required to be non-null.
    api = detect: {
        const get_string = context.GetString orelse break :detect .gl;
        const version = get_string(c.GL_VERSION);
        if (version == null) break :detect .gl;
        const str = std.mem.sliceTo(version, 0);
        break :detect if (std.mem.startsWith(u8, str, "OpenGL ES"))
            .gles
        else
            .gl;
    };

    // On OpenGL ES contexts glad's (desktop-GL-generated) loader leaves
    // gaps we must backfill; see the function comment.
    if (api == .gles) try loadEsBackfill();

    return res;
}

/// Entry points that our glad (generated for desktop `gl:core=4.3`) does
/// NOT load on an OpenGL ES context, even though they are core in OpenGL
/// ES 3.0/3.1 under the very same names: glad gates each version block on
/// the version parsed from GL_VERSION, and an ES 3.1 context parses as
/// "3.1", so everything introduced in desktop GL 3.2 through 4.3 —
/// sampler objects (desktop 3.3) and the separate vertex attribute
/// binding functions (desktop 4.3) — stays NULL.
///
/// Only names actually used by the renderer are listed; a name that is
/// not core in ES (e.g. glVertexAttribLFormat) must not be listed since
/// resolution is required to succeed.
const es_backfill_names = [_][:0]const u8{
    // Sampler objects: desktop GL 3.3, OpenGL ES 3.0.
    "glGenSamplers",
    "glDeleteSamplers",
    "glBindSampler",
    "glSamplerParameteri",
    // Separate vertex attribute binding: desktop GL 4.3, OpenGL ES 3.1.
    "glBindVertexBuffer",
    "glVertexAttribFormat",
    "glVertexAttribIFormat",
    "glVertexAttribBinding",
    "glVertexBindingDivisor",
};

/// Resolve the entry points above via EGL/GLES and store them into the
/// glad context. Resolution order per name: eglGetProcAddress (the
/// canonical resolver for the EGL context we're on; Mesa advertises
/// EGL_KHR_get_all_proc_addresses so core entry points are returned
/// too), then a plain dlsym on libGLESv2 (all these names are core ES,
/// so the library exports them directly).
fn loadEsBackfill() error{GLInitFailed}!void {
    const GlProc = *const fn () callconv(.c) void;

    var egl_lib: ?std.DynLib = std.DynLib.open("libEGL.so.1") catch null;
    defer if (egl_lib) |*l| l.close();
    const egl_gpa: ?*const fn ([*:0]const u8) callconv(.c) ?GlProc =
        if (egl_lib) |*l|
            l.lookup(
                *const fn ([*:0]const u8) callconv(.c) ?GlProc,
                "eglGetProcAddress",
            )
        else
            null;

    // NOTE: we deliberately never close this handle: dlsym'd pointers are
    // only valid while the library stays loaded. In practice libGLESv2 is
    // already resident (the GL stack loaded it for the current context),
    // so this at most bumps a refcount once per name resolution failure
    // path; contexts are loaded a handful of times per process.
    var gles_lib: ?std.DynLib = std.DynLib.open("libGLESv2.so.2") catch
        std.DynLib.open("libGLESv2.so") catch null;

    inline for (es_backfill_names) |name| {
        // e.g. "glGenSamplers" -> glad context field "GenSamplers".
        const field = name[2..];

        const proc: ?GlProc = proc: {
            if (egl_gpa) |gpa| if (gpa(name.ptr)) |p| break :proc p;
            if (gles_lib) |*l| if (l.lookup(GlProc, name)) |p| break :proc p;
            break :proc null;
        };

        @field(context, field) = @ptrCast(proc orelse {
            std.log.scoped(.opengl).warn(
                "failed to resolve required OpenGL ES entry point sym={s}",
                .{name},
            );
            return error.GLInitFailed;
        });
    }
}

pub fn unload() void {
    c.gladLoaderUnloadGLContext(&context);
    context = undefined;
}

pub fn versionMajor(res: c_uint) c_uint {
    return c.GLAD_VERSION_MAJOR(res);
}

pub fn versionMinor(res: c_uint) c_uint {
    return c.GLAD_VERSION_MINOR(res);
}
