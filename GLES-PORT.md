# OpenGL ES 3.1 renderer support

This branch teaches ghostty 1.3.1's OpenGL renderer to run on **OpenGL
ES 3.1** contexts, as a runtime-detected fallback used only when desktop
OpenGL 4.3 is unavailable. The concrete target is the Raspberry Pi 5 /
CM5 (Broadcom V3D 7.1, Mesa `v3d`), where ghostty previously died with
*"Unable to acquire an OpenGL context for rendering."* — but nothing in
the change is Pi-specific: it applies to any GPU whose desktop GL stops
short of 4.3 while GLES 3.1 works.

Five patches, one new file, no new build options, no new link-time
dependencies, no behavior change on systems with desktop GL 4.3.

## Motivation

- Ghostty's GL backend hard-requires **desktop OpenGL 4.3**
  (`src/renderer/OpenGL.zig`, `MIN_VERSION_MAJOR/MINOR`). What 4.3
  is actually used for — SSBOs, separate vertex attribute binding
  (`glBindVertexBuffer` / `glVertexAttrib*Format` /
  `glVertexBindingDivisor`), and `#version 430` shaders — is **all
  core in OpenGL ES 3.1**.
- V3D exposes desktop GL 3.3 and **GLES 3.1 natively** (Mesa
  `v3d_screen.c`: `glsl_feature_level = 330`, `essl_feature_level =
  310`). On the Pi's Wayland/EGL stack, desktop GL context creation
  fails outright (observed on hardware: GDK's 3.3-core and legacy
  attempts both fail), so GLES isn't merely "good enough" there — it is
  the only hardware-accelerated option.
- Upstream signal: in ghostty-org/ghostty discussion #11370 (an Android
  GLES 3.1 port of the renderer), maintainer @pluiedev wrote: "GLES
  would be interesting as a way to support devices with lower-end
  hardware […] If you can condense your changes into _just_ the GLES
  renderer we might take a look at it." This series is that
  condensation, written independently against 1.3.1: only the GLES
  renderer path, no Android, no `external_io`, nothing else.
- The status quo workaround is `LIBGL_ALWAYS_SOFTWARE=1` (llvmpipe
  advertises GL 4.5): it works but burns CPU and power, which is
  exactly what a Pi can't spare.

## Architecture of the change

The renderer stays one implementation: `src/renderer/generic.zig` over
the `OpenGL` GraphicsAPI wrapper. GLES is not a new backend; it is the
same backend tolerating a second context flavor. The pieces:

### 1. Context negotiation (patch 0005)

Which API GDK uses is a **display-wide** decision: per-surface GL
contexts share state with GDK's display context, and EGL cannot share
across client APIs, so the choice must be made before GTK initializes
GL — i.e. before `gtk_init`, via the documented `GDK_DISABLE` /
`GDK_DEBUG` environment knobs that ghostty already manipulates
(`setGtkEnv`). Ghostty currently sets `GDK_DISABLE=gles-api` ("Ghostty
can't use GLES"); that stays the default.

New: before GTK init, a ~200-line probe (`src/apprt/gtk/egl_probe.zig`)
dlopens `libEGL` (no link dependency) and asks two questions: can a
desktop GL 4.3 core context be created, and if not, can a GLES 3.1
context? Only in that second case does ghostty allow GLES
(`GDK_DISABLE=gl-api` on GTK 4.16+; on 4.14/4.15 it simply doesn't
disable GLES, which GDK already prefers there). Any probe failure —
no EGL, no display, GLX-only system — keeps today's behavior bit for
bit. The probe acquires its display via `eglGetPlatformDisplay`
(wayland → x11 → Mesa surfaceless, guided by session env vars),
because `eglGetDisplay(EGL_DEFAULT_DISPLAY)` resolves to a fixed
platform (often X11) whose initialization fails in pure Wayland
sessions — observed on hardware. `GHOSTTY_OPENGL_API=gl|gles` skips
the probe as an escape hatch.

The surface `GtkGLArea` template previously pinned `allowed-apis: gl;`,
which would override all of the above at the widget level and fail
context realization with "No GL API allowed" (observed on hardware);
it now allows `gl | gles`. Policy still lives in one place: the env
vars.

### 2. Function loading (patch 0001)

Ghostty loads GL through a vendored glad generated for desktop
`gl:core=4.3`. Two facts make an ES context loadable with the same
glad:

- glad's `GL_VERSION` parser already strips the "OpenGL ES " prefix, so
  an ES 3.1 context "loads" and reports 3.1;
- with Mesa + libglvnd, the proc addresses glad resolves (dlopen
  `libGL.so.1` + `glXGetProcAddressARB`) are API-agnostic dispatch
  stubs that follow the *current* context — including an EGL/GLES one.
  (Verified on hardware.)

`glad.zig` now records which client API the context implements
(`gl.glad.api`, from the version-string prefix) so the rest of the
renderer can adapt.

One trap needed fixing: glad gates each version-block of entry points
on the parsed version, and an ES context parses as "3.1" — so
everything introduced in desktop GL 3.2..4.3 stays NULL even when it is
**core in ES under the same name**: sampler objects (desktop 3.3 / ES
3.0) and separate vertex attribute binding (desktop 4.3 / ES 3.1).
Without intervention the first pipeline construction crashes on a NULL
`glVertexAttribBinding` (observed on hardware). On ES contexts, glad
load now backfills exactly those nine entry points via
`eglGetProcAddress` (Mesa advertises `EGL_KHR_get_all_proc_addresses`)
with a dlsym-on-`libGLESv2` fallback, and fails context preparation
cleanly if any are missing.

The alternative — regenerating glad with a second `gles2` API — was
rejected: glad2 emits a *separate* context struct and header per API,
which would force dual-context plumbing through every call site for
nine function pointers' worth of difference.

### 3. Shader dialect strategy (patch 0002)

Single-source shaders, dual comptime preludes. The GLSL sources drop
their `#version` directives and are kept valid in *both* GLSL 430 core
and GLSL ES 3.10; `renderer/opengl/shaders.zig` wraps each shader at
comptime into two variants —

```
#version 430 core                 #version 310 es
                                  precision highp float;
                                  precision highp int;
                                  precision highp sampler2D;
```

— and the variant matching the live context is chosen at runtime (with
GTK you don't know which context you'll get until realize). No runtime
allocation, no duplicated shader logic to drift apart. The few genuine
divergences sit behind `#ifdef GL_ES` (predefined by every ES
compiler).

What it took to make the sources dual-dialect:

- **No `sampler2DRect` in ES** → the glyph atlases become `GL_TEXTURE_2D`
  sampled with `texelFetch` at integer pixel coordinates — with nearest
  filtering and pixel-aligned quads this is behavior-identical (and is
  what the Metal backend already does). Applied to both dialects to
  avoid a per-dialect texture target.
- **Vertex-stage SSBOs are optional** — both GL 4.3 and GLES 3.1 allow
  `MAX_VERTEX_SHADER_STORAGE_BLOCKS == 0`, and Mesa's v3d *actually
  reports 0* for the vertex stage (`v3d_screen.c`) while fully
  supporting fragment-stage SSBOs (which `cell_bg.f.glsl` already
  requires on all hardware). The `cell_text` per-cell background color
  read moves from the vertex to the fragment stage: the vertex shader
  forwards the grid position plus a precomputed apply-min-contrast
  flag, preserving the original order of operations (min-contrast
  first, cursor color override second) exactly. Applied to both
  dialects; per-fragment cost is one SSBO load on glyph-covered pixels,
  on par with what `cell_bg` already does full-screen.
- **No interface blocks in GLSL ES 3.10** (they need
  EXT_shader_io_blocks) → the `cell_text` IO block is flattened to
  plain `in`/`out` variables.
- **No implicit conversions in GLSL ES** → explicit `0u` in uint
  comparisons, `vec2(textureSize(...))`, `int(grid_size.x)` casts.
- **No `layout(origin_upper_left)` in ES** → the two fragment shaders
  that depended on it compute `screen_size.y - gl_FragCoord.y` under
  `#ifdef GL_ES`.

All nine first-party shaders validate with `glslangValidator` in both
dialects, fed byte-identical to what the runtime compiles.

### 4. Renderer deltas for ES semantics (patch 0003)

- **Version gate** becomes `(GL >= 4.3) or (ES >= 3.1)`.
- **`GL_FRAMEBUFFER_SRGB` doesn't exist in ES** — writes to sRGB
  attachments are always encoded, by attachment format. For rendering
  that is exactly what the desktop path enables globally, so nothing is
  needed. For *presentation* it is a real problem: the desktop path
  presents by disabling `GL_FRAMEBUFFER_SRGB` and blitting the
  offscreen sRGB target raw into the GLArea's (non-sRGB) framebuffer.
  ES has no way to suppress the conversion, so a blit would decode
  sRGB→linear and wash out ghostty's default Linux blending mode
  (`alpha-blending = linear-corrected`). On ES, render targets are
  therefore **texture-backed** (instead of renderbuffer-backed) and
  presentation is a fullscreen-triangle draw that samples the target
  and re-encodes to sRGB in the shader, preserving the target's bytes
  exactly like the desktop blit does.
- **No `GL_BGRA` uploads in ES** (EXT_texture_format_BGRA8888 can't
  combine with sized sRGB internal formats) — BGRA data (color glyph
  atlas, kitty images) uploads as RGBA with an R/B **texture swizzle**
  (core ES 3.0). The swizzle applies after sRGB decode, which is
  channel-symmetric, so colors are unaffected.
- **Unsized `GL_RED` is not a valid ES internalformat** → sized `GL_R8`
  for the grayscale atlas on ES.
- **Debug output** (`glDebugMessageCallback`) needs ES 3.2 or
  KHR-suffixed entry points; skipped on ES, diagnostics only.

### 5. Custom ("shadertoy") shaders (patch 0004)

User shaders compile GLSL → SPIR-V → spirv-cross → backend language.
The GLSL backend hardcoded `#version 430` output; a `glsl_es` target
now makes spirv-cross emit GLSL ES 3.10 (highp defaults). Because the
needed dialect is only known once a context exists, the generic
renderer prefers an optional runtime `customShaderTarget()` on the
graphics API over the comptime `custom_shader_target` constant; Metal
and the constant behave exactly as before.

## Per-patch summary

| Patch | What | Why |
|---|---|---|
| **0001** `pkg/opengl: detect OpenGL vs OpenGL ES context API at load time` | Record the loaded context's client API in `glad.zig`; backfill the nine ES-core entry points glad's desktop loader skips on ES contexts (sampler objects, separate vertex attribute binding). | Everything downstream keys off `gl.glad.api`; without the backfill the first pipeline crashes on NULL `glVertexAttribBinding` (observed on hardware). |
| **0002** `renderer/opengl: dialect-neutral shaders with runtime GL/GLES selection` | Version-less dual-dialect GLSL sources + comptime GL/ES preludes with runtime selection; atlas → `texture2D`+`texelFetch`; `cell_text` bg-color SSBO read moved vertex→fragment; ES syntax fixes. | GLSL ES 3.10 compatibility; v3d has zero vertex-stage SSBOs, so the original shader could not even link there. |
| **0003** `renderer/opengl: accept OpenGL ES 3.1 contexts` | Gate `GL>=4.3 or ES>=3.1`; skip FRAMEBUFFER_SRGB/debug-output on ES; texture-backed targets + draw-present with sRGB re-encode; BGRA swizzle and `GL_R8` upload adaptations. | ES has no FRAMEBUFFER_SRGB toggle (a blit would decode sRGB and break linear blending), no BGRA-with-sized-sRGB uploads, no unsized `GL_RED`. |
| **0004** `renderer: emit GLSL ES for custom shaders on OpenGL ES contexts` | spirv-cross `glsl_es` output target; runtime `customShaderTarget()` hook in the generic renderer. | Custom shaders otherwise arrive as `#version 430` source an ES context can't compile. |
| **0005** `apprt/gtk: fall back to OpenGL ES when desktop OpenGL 4.3 is unavailable` | Pre-gtk-init EGL capability probe (dlopen'd, platform-aware); allow GLES via `GDK_DISABLE=gl-api` only when desktop GL 4.3 is impossible; GLArea `allowed-apis: gl | gles`; `GHOSTTY_OPENGL_API` escape hatch. | The GL-vs-GLES choice is display-wide and pre-init; desktop-GL systems must stay untouched, so it's capability-driven, not a config default. |

## Verification status

**Verified on hardware** (Raspberry Pi 5 / CM5, omarchy, Hyprland,
Wayland, mesa 26.1.7 v3d, GTK 4.22.4; aarch64 build with zig 0.15.2,
launched onto the live display and screenshot-verified):

- Probe detects "no desktop GL 4.3, GLES 3.1 available" via the wayland
  EGL platform; GDK creates GLES contexts; glad loads them
  (`loaded OpenGL ES 3.1`), including the entry-point backfill.
- All five pipelines compile and link on v3d's GLSL ES compiler.
- Correct rendering: per-cell backgrounds (fragment SSBO), 256-color
  and truecolor output, bold/italic, cursor, no vertical flip, correct
  gamma (linear-corrected blending via the sRGB draw-present), and
  color emoji in the correct channel order (BGRA swizzle).
- Fully interactive terminal; no GL errors or unhealthy frames logged.
- Every shader validates with glslangValidator in both dialects; the
  spirv-cross `glsl_es` path is covered by unit tests.

**Not yet verified**: custom shaders compiled by v3d itself (the
cross-compilation is unit-tested; the driver's acceptance of its output
is not), kitty-graphics images on-device (emoji already proved the
swizzle path), the GTK 4.14/4.15 branch of the fallback (tested stack is
4.22), X11/GLX sessions (probe deliberately leaves them on desktop GL),
long-session stress. The imgui-based inspector does not render under
GLES (cimgui's GL3 backend is desktop-GLSL-only) — it was equally
unavailable before, since the whole app failed.

## Upstreaming notes

- The series is against the v1.3.1 tag; `main` has moved since. The
  renderer abstraction (`generic.zig` + GraphicsAPI wrappers) is the
  post-1.2-rewrite architecture, so the shape of the change should
  carry forward, but a rebase is expected work.
- Behavior on desktop-GL-4.3 systems is intentionally unchanged, with
  two reviewable exceptions inside the renderer, both applied to *both*
  dialects for single-source shaders: the atlas rectangle-texture →
  `texelFetch` switch, and the `cell_text` vertex→fragment SSBO move.
  Both are argued above; both were validated (glslang for 430 core, and
  the desktop path still builds and runs).
- Judgment calls a maintainer may want to weigh in on: env-var-based
  API selection vs. a config option (chosen: capability probe, zero
  config); the glad backfill vs. regenerating glad with a `gles2` API
  (chosen: backfill, see §2); ES linear-blending support via
  draw-present vs. forcing gamma blending on ES (chosen: draw-present,
  because `linear-corrected` is the Linux default).
