# An experimental Vulkan renderer for ghostty with dmabuf presentation

This branch (`vulkan-dmabuf`, against the ghostty **1.3.1** tag) adds a
Vulkan graphics backend to ghostty's generic renderer and — because
GTK4 has no Vulkan drawing surface — presents frames by exporting the
offscreen render target as a **dmabuf** and handing it to GTK as a
`GdkDmabufTexture`. It renders correctly on the hardware that motivated
it (Raspberry Pi 5 / CM5, Broadcom V3D, Mesa v3dv) and on desktop
(AMD radv), and on the Pi it is measurably the fastest ghostty
pipeline tested: **19–30% higher sustained throughput than the GLES
3.1 port** of the same ghostty version.

It is an experiment, not a product: custom shaders and the terminal
inspector are not supported, and the branch builds only with
`-Drenderer=vulkan`. Read this document first; details live in
[BENCHMARK.md](BENCHMARK.md) (methodology + full numbers).

---

## 1. Motivation

Three facts collided:

1. **Ghostty's GL backend requires desktop OpenGL 4.3.** What 4.3
   actually buys it — SSBOs, separate vertex attribute binding,
   `#version 430` — is all core in GLES 3.1, but the V3D GPU on the
   Pi 5/CM5 exposes only desktop GL 3.3. Stock ghostty dies with
   *"Unable to acquire an OpenGL context"*; the distro workaround is
   `LIBGL_ALWAYS_SOFTWARE=1` (llvmpipe), which saturates all four
   cores (see the benchmark: 2–3.5× slower, 350% CPU).
2. **The same GPU has a conformant Vulkan 1.3 driver** (v3dv) — the
   best-supported modern API on this hardware.
3. **GTK4 has no public Vulkan surface.** No `GtkVulkanArea`, no way
   to get a `VkSurfaceKHR` for a widget. Any Vulkan backend must solve
   presentation some other way.

A companion effort ported ghostty's GL backend to GLES 3.1
(`gles-3.1-renderer` branch) — the pragmatic fix. This branch answers
the remaining question: **is a real Vulkan backend viable and worth
anything on this hardware, given the presentation problem?** A prior
feasibility study produced a compiling skeleton (the full GraphicsAPI
type surface + all 9 shaders ported to SPIR-V) and estimated the
presentation path as the highest-risk component. This branch takes
that skeleton to a rendering, benchmarked state.

## 2. Architecture

Ghostty's renderer is one generic implementation
(`src/renderer/generic.zig`) over a thin **GraphicsAPI** wrapper
(~10 files); Metal and OpenGL are the existing wrappers. This branch
adds `src/renderer/Vulkan.zig` + `src/renderer/vulkan/*` implementing
the same contract — `generic.zig` is untouched.

### Device layer (`vulkan/vk.zig`)

- Bindings via `@cImport(vulkan/vulkan_core.h)` with
  `VK_NO_PROTOTYPES`; `libvulkan.so.1` is dlopen'd at first renderer
  init and entry points resolved through `vkGetInstanceProcAddr` /
  `vkGetDeviceProcAddr` into explicit dispatch tables — no link-time
  Vulkan dependency of our own.
- One refcounted global `Device` shared by all surfaces (tabs, splits,
  windows): VkInstance/VkDevice/graphics queue, shared descriptor-set
  and pipeline layouts, a render-pass cache, a lazy pipeline cache, an
  immediate-submit command buffer for uploads, and per-frame command
  buffer + fence + descriptor pool.
- Required device extensions: `VK_KHR_external_memory_fd`,
  `VK_EXT_external_memory_dma_buf`; `VK_EXT_image_drm_format_modifier`
  used when present (LINEAR-tiling export fallback otherwise).

### Shaders and pipelines

The 9 first-party shaders were ported from ghostty's GLSL to
Vulkan-dialect GLSL and compiled to SPIR-V (glslc, `vulkan1.2`),
committed under `src/renderer/shaders/vulkan/`. The port's substance:

- GL's colliding binding namespaces remapped to
  `set 0 = {UBO b0, SSBO b1}`, `set 1 = {combined samplers b0..b1}`;
- `sampler2DRect` → `sampler2D` + `texelFetch` (identical pixel
  addressing; same choice the Metal backend makes);
- `gl_VertexID` → `gl_VertexIndex`; explicit varying locations;
  dropped `origin_upper_left` (Vulkan fragcoord is already top-left).

VkPipelines are created lazily keyed on (SPIR-V identity × attachment
format) — the target format depends on the blending config (BGRA
sRGB/UNORM) and custom-shader intermediates would be RGBA. Vertex
input state is derived at comptime from the same Zig structs the GL
backend reflects, so CPU-side data layouts are byte-identical across
backends. The GL→Vulkan Y flip is a negative-height viewport: the
terminal's top lands at image row 0, which is exactly what a dmabuf
consumer expects. Blending is the same single premultiplied mode
(ONE, ONE_MINUS_SRC_ALPHA) as GL/Metal.

Buffers are host-visible + host-coherent and persistently mapped
(V3D and most iGPUs are UMA); texture uploads go through a transient
staging buffer and an immediate fence-waited submit. Image layouts
follow a fixed protocol (textures steady-state SHADER_READ_ONLY,
targets end frames in GENERAL) so no layout state lives in structs
that `generic.zig` copies by value.

### Presentation: the dmabuf path (the point of the experiment)

Per frame:

1. The render target is an offscreen `VkImage`
   (`B8G8R8A8_{UNORM,SRGB}`) created with exportable memory and DRM
   modifier tiling, modifier list = `{ LINEAR }`. LINEAR is chosen
   deliberately: universally importable by GSK and compositors; V3D's
   UIF tiling is left as a future negotiation (v3dv can export it —
   probed — but import compatibility wasn't worth the first-step
   risk). Stride/offset come from `vkGetImageSubresourceLayout`; the
   fd from `vkGetMemoryFdKHR`, once per target.
2. `generic.zig` records the usual frame graph (bg color → cell
   backgrounds via SSBO → instanced glyphs from two atlases → kitty
   images) into one render pass.
3. `Frame.complete` submits and **waits the fence** — the Vulkan
   equivalent of the GL backend's glFinish-before-present. Deliberate
   compromise: correct without `VK_KHR_external_fence_fd`→sync_file
   plumbing (`GdkDmabufTextureBuilder` has no explicit-sync input),
   and it keeps the GL-vs-Vulkan comparison fair since both serialize
   per frame. Cost measured, not guessed (§4).
4. `present()` dups the fd and hands it to the GTK apprt, which builds
   a `GdkDmabufTexture` (ARGB8888 fourcc, LINEAR modifier,
   premultiplied; a *new* GdkTexture per frame — they're immutable by
   contract — wrapping the same buffer; destroy-notify closes the dup)
   and sets it as the paintable of the surface's **GtkPicture**.
5. GSK composites it; on Wayland the dmabuf imports as an EGLImage
   (no CPU copy) and can be passed through to the compositor when the
   scene allows. Three targets rotate (`swap_chain_count = 3`, like
   Metal) so the compositor can keep reading frame N-1 while N
   renders.

### GTK apprt changes

The `GtkGLArea` is gone from the surface template, replaced by a
`GtkPicture` (`content-fit: fill`). Three plumbing consequences:

- **Resize**: GLArea's `resize` signal has no Picture equivalent, and
  a `size_allocate` vfunc override turned out to be silently bypassed
  (see §3). An invisible `GtkDrawingArea` overlay child — the one
  plain widget with a real resize signal — feeds pixel sizes to the
  renderer (`api.setSurfaceSize`; Vulkan has no GL viewport to query).
- **Draw scheduling**: `redraw()` arms a one-shot frame-clock tick
  callback that calls `renderer.drawFrame(true)` on the main thread —
  same threading model and coalescing as the GLArea render signal
  (`must_draw_from_app_thread` stays true; idle CPU is 0%).
- **GDK env**: ghostty's `GDK_DISABLE=gles-api` is not set for Vulkan
  builds — ghostty itself needs no GL, but GSK still has to composite,
  and on GL-4.3-less hardware GLES is GSK's only hardware path.

## 3. Two bugs the hardware found

Both were invisible in code review and immediate on a live GPU:

1. **`size_allocate` vfuncs are dead code on AdwBin subclasses.**
   GhosttySurface extends `AdwBin`, which installs a `GtkBinLayout`
   layout manager — and GTK4 calls the widget's `size_allocate` vfunc
   *only when no layout manager is set*. The override compiled, bound,
   and never ran: no size, no surface init, blank window. Fixed with
   the DrawingArea size probe.
2. **`finalizeSurfaceInit` is called on a dead copy** —
   `src/Surface.zig` (upstream 1.3.1 code) initializes the renderer
   into a local, copies it into `self.renderer`, then calls
   `finalizeSurfaceInit` on the *local*. Any state the hook stores is
   silently lost. GL and Metal never noticed because their hooks store
   nothing; the Vulkan backend stores the apprt surface pointer for
   presentation there, so every frame was silently dropped. This is a
   latent upstream bug worth reporting independently of this branch.

A third finding, outside this branch: the GLES port's
`GHOSTTY_OPENGL_API=gles` escape hatch does not actually force GLES on
GTK 4.14/4.15 (its fallback assumes GDK prefers GLES there; desktop
stacks disagree). Irrelevant on the Pi's GTK 4.22.

## 4. Results

Full methodology and tables: [BENCHMARK.md](BENCHMARK.md). Medians of
3, ReleaseFast builds, same session and config per machine.

**Raspberry Pi CM5** (Hyprland seat, 2560×1600, GTK 4.22, Mesa 26.1.7):

| Test | vulkan-dmabuf (v3dv) | GLES 3.1 (v3d) | software GL (llvmpipe) |
|---|---|---|---|
| cat 50 MB ASCII | **3.84 s** / 111% CPU | 4.74 s / 80% | 9.58 s / 351% |
| cat 200k colored lines | **1.94 s** / 110% | 2.75 s / 78% | 3.29 s / 347% |
| seq 1..2M | **2.24 s** / 104% | 3.19 s / 75% | 7.88 s / 333% |
| clear+redraw ×400 | 0.32 s / 62% | **0.29 s** / 41% | 0.85 s / 320% |
| GPU memory (V3D BO delta) | 109 MB | 62 MB | n/a |
| idle CPU | 0.2% | 0.4% | — |

Vulkan wins sustained throughput by 19–30%, paying ~35% more process
CPU and ~47 MB more GPU memory — exactly the three 2560×1600 BGRA
dmabuf targets (a 2-deep chain would nearly halve it). Software GL
confirms the stakes: 2–3.5× slower with all cores saturated.

**x86_64 / radv** (headless sway, GTK 4.14.5): Vulkan-dmabuf is at
parity with ghostty's desktop-GL backend on every workload — the
dmabuf presentation path (fence wait, per-step descriptor sets,
per-frame GdkTexture wrap) costs nothing measurable on a fast GPU.

**v3dv capabilities probed on device**: Vulkan 1.3.354; LINEAR
modifier valid for color attachment + dmabuf export (max 4096×4096 — a
real ceiling for this design on wider-than-4K displays); UIF also
exportable; vertex-stage SSBOs fully supported (the v3d *GL* driver's
zero-vertex-SSBO limitation does not exist under Vulkan, so the cell
shaders run unmodified).

## 5. Status: verified vs missing

Verified (screenshot-confirmed on both GPUs): glyph rendering,
per-cell backgrounds (SSBO path), 16-color + truecolor, bold / italic
/ underline, cursor + cursor-color inversion path, color emoji in
correct channel order (BGRA atlas), linear-blending sRGB targets,
window transparency (premultiplied dmabuf), live resize with target
recreation, multi-frame target rotation, clean idle.

Also verified (CM5/v3dv, screenshot-confirmed): **kitty graphics
images** — PNG transmitted via chunked APC (`a=T,f=100`), rendered at
the correct cell position/size/orientation, and surviving live window
resizes (dmabuf target recreation) with the image on screen. Getting
there took three fixes the first hardware run flushed out: transient
image vertex buffers were destroyed before frame submission (now
deferred to the frame fence, mirroring `pending_framebuffers`), image
steps bound a descriptor set whose globals UBO binding was never
written (the pass now carries the last-seen uniforms forward, matching
GL/Metal's persistent-binding semantics), and the image quad was
emitted at NDC z = -1 — inside GL's clip volume, outside Vulkan's
[0,1] — so every image was silently clipped (image.v.glsl now uses
z = 0 like cell_text).

Missing / untested:

- **Custom (shadertoy) shaders**: not implemented (would add a
  `.spirv` arm to `shadertoy.Target`; shadertoy.zig already produces
  SPIR-V internally, so this is *easier* than GL/Metal — just undone).
- **Terminal inspector**: imgui's GL backend; equally unavailable
  under the GLES port on this hardware.
- Kitty **animation/z-layer stress** and unicode-placeholder (virtual)
  placements: the standard placement path is verified above; these
  variants still haven't been exercised on device.
- Multi-window/split soak testing, X11 sessions, fractional-scaling
  edge cases, displays wider than 4096 px (hard v3dv export limit).

## 6. When to choose this over the GLES port

Choose **GLES 3.1** (the `gles-3.1-renderer` branch) if the goal is a
working terminal on the Pi with the least code and the only realistic
upstream path: it's a ~5-patch diff to the existing backend, keeps the
GLArea presentation, and upstream has signaled willingness to look at
exactly that shape. Both backends are fluid in interactive use; the
Vulkan throughput edge rarely matters at a shell prompt.

Choose (or extend) **Vulkan-dmabuf** when the goals outgrow GL:

- explicit sync / present-timing control (the fence-wait compromise
  can be replaced with `VK_KHR_external_fence_fd` → sync_file when a
  consumer API exists for it);
- maximum sustained throughput on V3D-class hardware (19–30% here);
- HDR / format control, or a future where GL is dropped system-wide;
- or if GTK ever ships a Vulkan surface — this branch's renderer
  survives that transition unchanged; only `present()` shrinks.

Its structural costs are equally honest: a fourth backend plus GTK
apprt surgery is a permanent fork today (upstream declined platform
expansion), the branch is Vulkan-only (`-Drenderer=vulkan` — keeping
the GL apprt path compiling was out of scope), and feature gaps above
remain. The experiment's conclusion: **the missing GTK Vulkan surface
is not a blocker — dmabuf presentation solves it at zero measured
cost — and on the Pi the Vulkan backend is the fastest option; but the
GLES port remains the right daily-driver engineering choice.**
