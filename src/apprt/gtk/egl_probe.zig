//! Runtime probe of the system's OpenGL capabilities via EGL.
//!
//! Ghostty's renderer requires desktop OpenGL 4.3 or OpenGL ES 3.1. Which
//! kind of context GDK creates is a display-wide decision that must be
//! made before GTK initializes GL (per-surface GL contexts share state
//! with the display's context, and EGL cannot share across client APIs),
//! and it is controlled through GDK environment variables that must be set
//! before gtk_init. At that point no GL context exists yet, so we probe
//! with EGL directly: can a desktop GL 4.3 core context be created, and
//! if not, can a GLES 3.1 context?
//!
//! libEGL is loaded dynamically so this adds no link-time dependency, and
//! any failure (no EGL, no display, old EGL, GLX-only systems) simply
//! reports .unknown, in which case ghostty behaves exactly as before this
//! probe existed (desktop GL only).
//!
//! The probe uses its own EGLDisplay from eglGetDisplay(EGL_DEFAULT_DISPLAY)
//! (its own native display connection) and terminates it before returning,
//! so it cannot interfere with the EGLDisplay GTK later creates for its
//! own native display handle.

const std = @import("std");

const log = std.log.scoped(.gtk_egl_probe);

pub const Result = enum {
    /// A desktop OpenGL 4.3 core context can be created. Ghostty should
    /// keep its existing desktop GL behavior.
    gl,

    /// Desktop OpenGL 4.3 is NOT available, but an OpenGL ES 3.1 context
    /// can be created (e.g. Raspberry Pi 4/5, where Mesa's v3d exposes
    /// desktop GL 3.3 but GLES 3.1). Ghostty should let GDK use GLES.
    gles,

    /// Could not determine anything; leave behavior unchanged.
    unknown,
};

// Minimal EGL definitions (see eglplatform.h / egl.h).
const EGLDisplay = ?*anyopaque;
const EGLConfig = ?*anyopaque;
const EGLContext = ?*anyopaque;
const EGLint = i32;
const EGLenum = c_uint;
const EGLBoolean = c_uint;

const EGL_NONE: EGLint = 0x3038;
const EGL_RENDERABLE_TYPE: EGLint = 0x3040;
const EGL_OPENGL_BIT: EGLint = 0x0008;
const EGL_OPENGL_ES3_BIT: EGLint = 0x0040;
const EGL_OPENGL_API: EGLenum = 0x30A2;
const EGL_OPENGL_ES_API: EGLenum = 0x30A0;
const EGL_CONTEXT_MAJOR_VERSION: EGLint = 0x3098;
const EGL_CONTEXT_MINOR_VERSION: EGLint = 0x30FB;
const EGL_CONTEXT_OPENGL_PROFILE_MASK: EGLint = 0x30FD;
const EGL_CONTEXT_OPENGL_CORE_PROFILE_BIT: EGLint = 0x0001;
const EGL_PLATFORM_X11_KHR: EGLenum = 0x31D5;
const EGL_PLATFORM_WAYLAND_KHR: EGLenum = 0x31D8;
const EGL_PLATFORM_SURFACELESS_MESA: EGLenum = 0x31DD;

const Egl = struct {
    getDisplay: *const fn (?*anyopaque) callconv(.c) EGLDisplay,
    initialize: *const fn (EGLDisplay, ?*EGLint, ?*EGLint) callconv(.c) EGLBoolean,
    terminate: *const fn (EGLDisplay) callconv(.c) EGLBoolean,
    bindAPI: *const fn (EGLenum) callconv(.c) EGLBoolean,
    chooseConfig: *const fn (
        EGLDisplay,
        [*]const EGLint,
        ?[*]EGLConfig,
        EGLint,
        *EGLint,
    ) callconv(.c) EGLBoolean,
    createContext: *const fn (
        EGLDisplay,
        EGLConfig,
        EGLContext,
        [*]const EGLint,
    ) callconv(.c) EGLContext,
    destroyContext: *const fn (EGLDisplay, EGLContext) callconv(.c) EGLBoolean,

    const symbols = .{
        .{ "getDisplay", "eglGetDisplay" },
        .{ "initialize", "eglInitialize" },
        .{ "terminate", "eglTerminate" },
        .{ "bindAPI", "eglBindAPI" },
        .{ "chooseConfig", "eglChooseConfig" },
        .{ "createContext", "eglCreateContext" },
        .{ "destroyContext", "eglDestroyContext" },
    };

    fn init(lib: *std.DynLib) ?Egl {
        var result: Egl = undefined;
        inline for (symbols) |entry| {
            @field(result, entry[0]) = lib.lookup(
                @FieldType(Egl, entry[0]),
                entry[1],
            ) orelse {
                log.debug("EGL symbol not found sym={s}", .{entry[1]});
                return null;
            };
        }
        return result;
    }
};

/// Probe what kind of GL context this system can provide. This is
/// best-effort and must only be called before GTK is initialized.
pub fn probe() Result {
    var lib = std.DynLib.open("libEGL.so.1") catch
        std.DynLib.open("libEGL.so") catch {
            log.info("libEGL not found, GL capability probe skipped", .{});
            return .unknown;
        };
    defer lib.close();

    const egl = Egl.init(&lib) orelse return .unknown;

    // eglGetPlatformDisplay is EGL 1.5 core; resolve it optionally so an
    // ancient EGL still falls back to eglGetDisplay below.
    const getPlatformDisplay = lib.lookup(
        *const fn (EGLenum, ?*anyopaque, ?[*]const isize) callconv(.c) EGLDisplay,
        "eglGetPlatformDisplay",
    );

    // Acquire and initialize a display. eglGetDisplay(EGL_DEFAULT_DISPLAY)
    // alone is not enough: Mesa resolves the default display to a specific
    // platform (often X11) and initialization then fails in a pure Wayland
    // session. So we explicitly try, in order: the window-system platforms
    // the session environment says are present, then Mesa's surfaceless
    // platform (which needs no window system at all and exercises the same
    // driver capabilities), then the legacy default-display path.
    const dpy: EGLDisplay = dpy: {
        if (getPlatformDisplay) |gpd| {
            const candidates = [_]struct { EGLenum, []const u8, ?[:0]const u8 }{
                .{ EGL_PLATFORM_WAYLAND_KHR, "wayland", "WAYLAND_DISPLAY" },
                .{ EGL_PLATFORM_X11_KHR, "x11", "DISPLAY" },
                .{ EGL_PLATFORM_SURFACELESS_MESA, "surfaceless", null },
            };
            for (candidates) |candidate| {
                const platform, const name, const env = candidate;
                // Only try window-system platforms that the session
                // environment says are present.
                if (env) |e| if (std.posix.getenv(e) == null) continue;
                const d = gpd(platform, null, null);
                if (d == null) continue;
                if (egl.initialize(d, null, null) == 0) continue;
                log.debug("EGL initialized platform={s}", .{name});
                break :dpy d;
            }
        }

        // Legacy fallback: let EGL pick the default display.
        const d = egl.getDisplay(null);
        if (d != null and egl.initialize(d, null, null) != 0) {
            log.debug("EGL initialized via default display", .{});
            break :dpy d;
        }

        log.info("no usable EGL display, GL capability probe skipped", .{});
        return .unknown;
    };
    defer _ = egl.terminate(dpy);

    // Can we get a desktop OpenGL 4.3 core context?
    if (tryContext(
        egl,
        dpy,
        EGL_OPENGL_API,
        EGL_OPENGL_BIT,
        &[_]EGLint{
            EGL_CONTEXT_MAJOR_VERSION,    4,
            EGL_CONTEXT_MINOR_VERSION,    3,
            EGL_CONTEXT_OPENGL_PROFILE_MASK,
            EGL_CONTEXT_OPENGL_CORE_PROFILE_BIT,
            EGL_NONE,
        },
    )) {
        log.debug("EGL probe: desktop OpenGL 4.3 available", .{});
        return .gl;
    }

    // Desktop GL 4.3 is unavailable; can we get an OpenGL ES 3.1 context?
    if (tryContext(
        egl,
        dpy,
        EGL_OPENGL_ES_API,
        EGL_OPENGL_ES3_BIT,
        &[_]EGLint{
            EGL_CONTEXT_MAJOR_VERSION, 3,
            EGL_CONTEXT_MINOR_VERSION, 1,
            EGL_NONE,
        },
    )) {
        log.info("EGL probe: no desktop OpenGL 4.3, but OpenGL ES 3.1 available", .{});
        return .gles;
    }

    log.info("EGL probe: neither desktop OpenGL 4.3 nor OpenGL ES 3.1 available", .{});
    return .unknown;
}

fn tryContext(
    egl: Egl,
    dpy: EGLDisplay,
    api: EGLenum,
    renderable_bit: EGLint,
    context_attribs: [*]const EGLint,
) bool {
    if (egl.bindAPI(api) == 0) return false;

    const config_attribs = [_]EGLint{
        EGL_RENDERABLE_TYPE, renderable_bit,
        EGL_NONE,
    };
    var config: EGLConfig = null;
    var num_config: EGLint = 0;
    if (egl.chooseConfig(
        dpy,
        &config_attribs,
        @ptrCast(&config),
        1,
        &num_config,
    ) == 0) return false;
    if (num_config < 1) return false;

    const ctx = egl.createContext(dpy, config, null, context_attribs);
    if (ctx == null) return false;
    _ = egl.destroyContext(dpy, ctx);
    return true;
}
