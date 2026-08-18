# Vulkan renderer with dmabuf presentation (experiment)

This branch (`vulkan-dmabuf`) takes the compiling-but-stubbed Vulkan
backend skeleton for ghostty 1.3.1 to an actually-rendering state on
the Raspberry Pi CM5 (Broadcom V3D 7.1, Mesa v3dv), using **offscreen
Vulkan rendering + dmabuf export + GdkDmabufTexture presentation**.
Its purpose is a head-to-head comparison against the working GLES 3.1
port of the same ghostty version (`gles-3.1-renderer` branch), to
answer: *is a Vulkan backend worth anything on this hardware, given
that GTK4 has no Vulkan drawing surface?*

**This branch builds only with `-Drenderer=vulkan`.** The GTK apprt
was modified in ways that assume the Vulkan GraphicsAPI (see below);
keeping the GL path compiling was explicitly out of scope for the
experiment.

## Architecture

The renderer abstraction is unchanged: `generic.zig` drives a
GraphicsAPI implementation (`src/renderer/Vulkan.zig` +
`src/renderer/vulkan/*`), exactly like the Metal/OpenGL backends.

### Device layer (`vulkan/vk.zig`)

- Bindings come from `@cImport(vulkan/vulkan_core.h)` with
  `VK_NO_PROTOTYPES`; `libvulkan.so.1` is dlopen'd at first renderer
  init and entry points resolved via `vkGetInstanceProcAddr` /
  `vkGetDeviceProcAddr` into explicit dispatch tables. No link-time
  Vulkan dependency from our code (GTK4 links libvulkan anyway).
- One refcounted global `Device` is shared by all surfaces (splits,
  tabs, windows), holding the VkInstance/VkDevice/graphics queue, the
  descriptor set layouts, a render pass cache, a lazy pipeline cache,
  an immediate-submit command buffer for uploads, and the per-frame
  command buffer + fence + descriptor pool.
- Required device extensions: `VK_KHR_external_memory_fd`,
  `VK_EXT_external_memory_dma_buf`. Optional:
  `VK_EXT_image_drm_format_modifier` (used when present; otherwise
  LINEAR-tiling export fallback).

### Descriptor / pipeline design

GL's colliding binding namespaces were remapped when the shaders were
ported to SPIR-V (see `src/renderer/shaders/vulkan/`):

    set 0, binding 0: Globals UBO           (vertex | fragment)
    set 0, binding 1: bg cells SSBO         (vertex | fragment)
    set 1, binding 0..1: combined samplers  (vertex | fragment)

One shared VkPipelineLayout serves all five pipelines (`bg_color`,
`cell_bg`, `cell_text`, `image`, `bg_image`). Descriptor sets are
allocated per draw step from a pool reset each frame (a handful of
sets per frame; wasteful in principle, immeasurable here).

VkPipelines are created lazily keyed on (SPIR-V identity, attachment
format) because the render target format depends on the blending
config (BGRA sRGB vs UNORM) and custom-shader intermediates would be
RGBA. Vertex input state is derived at comptime from the same Zig
structs the GL backend reflects (`vk.vertexAttrs`), so the CPU-side
data layout is byte-identical to GL/Metal.

The GL→Vulkan Y flip is a negative-height viewport
(VK_KHR_maintenance1 semantics, core since 1.1): ghostty's projection
matrix maps the terminal top to NDC +Y; the flipped viewport lands it
at image row 0, which is what a dmabuf consumer expects.

### Buffers, textures, uploads

- Buffers are host-visible + host-coherent, persistently mapped;
  `sync` is a memcpy. On V3D this is fine: it is a UMA GPU and every
  memory type is device-local. Growth policy matches GL (2x).
- Textures (font atlases, kitty images) are optimal-tiled; uploads go
  through a transient staging buffer and an **immediate fence-waited
  submit** per `replaceRegion`. This is the simplest correct thing;
  glyph-atlas bursts (e.g. first paint) issue several small submits.
  Documented compromise, measured in BENCHMARK.md.
- Layout protocol: textures live in SHADER_READ_ONLY_OPTIMAL except
  during uploads/attachment use; targets end each frame in GENERAL
  (external consumer). Layout state is *not* stored in the structs
  (generic.zig copies them by value); the protocol makes it static.

## The presentation path (the point of the experiment)

GTK4 has no public Vulkan surface, so presentation is:

1. `Target` = offscreen VkImage, `B8G8R8A8_{UNORM,SRGB}`, created
   with `VkExternalMemoryImageCreateInfo(DMA_BUF)` and (preferred)
   `VK_IMAGE_TILING_DRM_FORMAT_MODIFIER_EXT` with an explicit modifier
   list of `{ DRM_FORMAT_MOD_LINEAR }`; dedicated exportable memory;
   fd from `vkGetMemoryFdKHR`; stride/offset from
   `vkGetImageSubresourceLayout` (memory plane 0).
2. `generic.zig` renders the frame into it (one render pass, the same
   frame graph as GL/Metal).
3. `Frame.complete` submits the command buffer and **waits the fence**
   (see Synchronization below), then calls `present`.
4. `present` dups the fd and calls into the GTK apprt
   (`Surface.presentDmabuf`), which builds a `GdkDmabufTexture`
   (`GdkDmabufTextureBuilder`: ARGB8888 fourcc, LINEAR modifier,
   premultiplied) and sets it as the paintable of the surface's
   `GtkPicture`. The texture's destroy callback closes the dup'd fd.
5. GSK composites the picture; on Wayland with the ngl renderer the
   dmabuf can be imported as an EGLImage (GPU, zero CPU copies) and,
   when the scene allows, passed through to the compositor as a
   subsurface without even a GPU copy.

A new GdkTexture is built per presented frame (GdkTextures are
immutable by contract; wrapping the same dmabuf in a fresh texture is
the supported way to signal new content). The three swap-chain targets
(`swap_chain_count = 3`, like Metal) rotate so the compositor can keep
scanning out frame N-1 while frame N renders.

### GTK apprt changes

- `ui/1.2/surface.blp`: the `GLArea` is now a `GtkPicture`
  (`render_area`, `content-fit: fill`).
- `class/surface.zig`:
  - realize/unrealize handlers no longer touch GL; they keep the
    renderer's `displayRealized`/`displayUnrealized` balanced via an
    explicit flag (GTK's realize/allocate ordering is not relied on).
  - The GLArea `resize` signal is replaced by a `size_allocate`
    vfunc override, which converts to pixels via the widget scale
    factor, updates the renderer's size (`api.setSurfaceSize` — Vulkan
    has no GL viewport to query), and triggers surface init on first
    allocation, exactly like the old flow.
  - `redraw()` schedules a frame-clock **tick callback** that calls
    `renderer.drawFrame(true)` on the main thread — the same
    main-thread draw model and coalescing behavior as the GLArea
    render signal (`must_draw_from_app_thread` stays true, so the
    GL-vs-Vulkan comparison is apples-to-apples on threading).
- `class/application.zig`: `GDK_DISABLE=gles-api` is *not* set for
  Vulkan builds — ghostty itself needs no GL, but GSK still has to
  composite, and on GL-4.3-less hardware (the Pi) GLES is its only
  hardware path. GSK's own Vulkan renderer stays disabled for
  determinism.

## Compromises (all deliberate, all measurable)

| Compromise | Why | Cost |
|---|---|---|
| LINEAR dmabuf layout | universally importable by GSK/compositor; avoids UIF modifier negotiation as a first step | V3D TLB stores raster instead of UIF; potentially slower stores + slower compositor sampling |
| CPU fence wait before present (glFinish-equivalent) | correctness without `VK_KHR_external_fence_fd`→sync_file plumbing; GdkDmabufTextureBuilder has no explicit-sync input, and relying on implicit sync alone is driver-dependent | serializes CPU/GPU per frame; same behavior as the GL backend's `glFinish`, so the comparison stays fair |
| Immediate fence-waited submits for texture uploads | simplicity | atlas-update bursts stall; visible in first-paint and glyph-heavy workloads |
| One frame's GPU work in flight | consequence of the fence wait | GPU idles between frames; swap chain only decouples the *compositor*, not our own pipeline |
| New GdkTexture per frame | GdkTexture immutability contract | per-frame builder + EGLImage import overhead in GSK (small) |
| No custom (shadertoy) shaders | needs a `.spirv` shadertoy.Target arm | feature gap vs GL backend, irrelevant to the benchmark |
| Terminal inspector non-functional | imgui is GL-only | same as GLES port |

## Verification status

### x86_64 / radv (verified rendering)

Full remote GUI verification on an AMD Ryzen 9 9955HX iGPU
(RADV RAPHAEL_MENDOCINO, Mesa 25.2.8, Vulkan 1.4), Ubuntu 24.04,
**GTK 4.14.5** (the oldest GTK with GdkDmabufTextureBuilder — all APIs
used exist there), under a headless sway 1.9 session (wlroots headless
backend with a real GPU renderer; `zwp_linux_dmabuf_v1` v4 advertised,
so the GTK dmabuf import path is honestly exercised):

- Vulkan device init, LINEAR-modifier dmabuf targets
  (`modifier=0x0`, stride/offset from subresource layout), 3-target
  swap chain, per-frame fence-wait + `GdkDmabufTextureBuilder` import:
  all working; screenshot-verified correct output.
- Correct: text/glyphs, per-cell backgrounds (SSBO path), 16-color +
  truecolor fg/bg, bold/italic/underline, cursor, no vertical flip
  (negative-viewport convention confirmed), color emoji in correct
  channel order (red/green/blue squares — BGRA atlas + sRGB), live
  window resize with target recreation (1920x1035 -> 900x655).

Two real bugs were found and fixed during this bring-up, both
invisible on paper and immediate on hardware:

1. **size_allocate vfunc bypassed**: GhosttySurface extends AdwBin,
   whose GtkBinLayout layout manager makes GTK skip the widget's
   size_allocate vfunc entirely — the renderer never learned its size
   and the surface never initialized. Fixed with an invisible
   GtkDrawingArea overlay child (the one plain widget with a real
   resize signal).
2. **finalizeSurfaceInit on a dead copy** (`src/Surface.zig`): the
   core called the hook on the local renderer variable *after* copying
   it into `self.renderer`, so the apprt surface pointer the Vulkan
   backend stores there was lost and every present() was silently
   dropped. GL/Metal never noticed because their hooks store nothing.

### CM5 / v3dv (verified rendering)

Verified on the live omarchy Hyprland seat session (2560x1600, GTK
4.22.4, Mesa 26.1.7 v3dv, Vulkan 1.3.354 on V3D 7.1.10.2),
screenshot-confirmed: correct glyphs/colors/per-cell backgrounds,
color emoji in correct channel order, cursor, window transparency
(premultiplied dmabuf composited by Hyprland), clean resize. LINEAR
modifier accepted by v3dv for color-attachment + export
(4096x4096 max — a hard ceiling for this design on wider displays);
vertex-stage SSBOs confirmed supported by v3dv (8/stage), so the
unmodified cell shaders run as-is. Benchmarks and the final verdict:
see BENCHMARK.md.
