# Vulkan-dmabuf vs GLES 3.1 on the Raspberry Pi CM5

Head-to-head comparison of three ghostty 1.3.1 builds on the same
hardware, session, and font/config:

| Build | Renderer | Presentation | Binary |
|---|---|---|---|
| **GLES** | `GenericRenderer(OpenGL)` on GLES 3.1 (`1.3.1.gles-4`, ReleaseFast) | GTK GLArea (draw-present with sRGB re-encode) | `/usr/bin/ghostty` |
| **Vulkan** | `GenericRenderer(Vulkan)` on v3dv (`1.3.1-vkdma`, ReleaseFast) | offscreen VkImage → dmabuf → GdkDmabufTexture → GtkPicture | `~/vkdma-rel/bin/ghostty` |
| **Software GL** (baseline) | `GenericRenderer(OpenGL)` on llvmpipe GL 4.5 | GTK GLArea (blit) | `LIBGL_ALWAYS_SOFTWARE=1 /usr/bin/ghostty` |

## Environment

- Raspberry Pi CM5 (BCM2712, V3D 7.1), 16k-page kernel 6.18.44-1-rpi
- omarchy (Arch Linux ARM), Hyprland (Wayland), GTK 4.22.4,
  Mesa 26.1.7 (v3d GL, v3dv Vulkan), vulkan-icd-loader 1.4.357
- Same monitor/mode for all runs; same default omarchy ghostty config.

## Methodology

`~/bench/term-bench.sh <label>` runs *inside* the terminal under test:

1. **cat-50MB-ascii** — `cat` of a 50 MB plain-ASCII file (200-col
   lines): raw PTY→parser→render throughput, minimal styling.
2. **cat-200k-colored** — 200k lines with per-line SGR color: exercises
   per-cell background/foreground paths (SSBO reads on both backends).
3. **seq-2M** — `seq 1 2000000`: many short lines, scroll-heavy.

For each test we record wall time (`/usr/bin/time`) and the ghostty
process's CPU% over the test window (utime+stime delta from
`/proc/<pid>/stat`). Each test runs N=3; the table reports the median.
vtebench was not available (no Rust toolchain on the device); the
workloads above are the standard poor-man's equivalents and are
sufficient to rank the backends.

Memory: `VmRSS` from `/proc/<pid>/status` after the workload, plus
(where accessible) V3D GPU allocation info. Reading
`/sys/kernel/debug/dri/*/bo_stats` requires root — ask the operator to
run: `sudo cat /sys/kernel/debug/dri/0/bo_stats` (or `dri/1`).

Caveats for interpretation:

- Terminal throughput benchmarks are dominated by the VT parser and
  damage tracking, not the GPU backend; the render-side difference
  shows up mainly in CPU% (renderer overhead per frame) and in
  perceived smoothness, not in `cat` wall time.
- Both backends draw on the GTK main thread and hard-sync per frame
  (GL: glFinish; Vulkan: fence wait), so the comparison is fair on
  threading/sync architecture.

## Results — x86_64 / radv (headless), 2026-08-18

Interim comparison run before Pi hardware access, on the same machine
used for rendering verification: AMD Ryzen 9 9955HX iGPU (RADV, Mesa
25.2.8), Ubuntu 24.04, GTK 4.14.5, headless sway 1.9 (GPU-backed
wlroots headless; `zwp_linux_dmabuf_v1` v4). Both candidates are
ReleaseFast builds of their branches at 191x51 cells, run in the same
session with the updated harness (3 iterations per test; medians
below; CPU% = ghostty process utime+stime over the test window).

| Test | gles-branch, desktop GL 4.6 | vulkan-dmabuf (radv) |
|---|---|---|
| cat 50MB ASCII | **0.42 s** / 174% CPU | **0.44 s** / 169% CPU |
| cat 200k colored lines | **0.28 s** / 165% CPU | **0.28 s** / 171% CPU |
| seq 1..2000000 | **0.73 s** / 149% CPU | **0.73 s** / 152% CPU |
| clear+redraw x400 | **0.14 s** / 83% CPU | **0.13 s** / 81% CPU |
| RSS after bench | 218 MB | 215 MB |
| idle CPU (5 s window) | 0.0% | 0.0% |

Observations:

- **The backends are indistinguishable on throughput** on a
  desktop-class GPU: all workloads are dominated by the VT
  parser/damage tracking, exactly as predicted in the methodology.
  The important negative result: the Vulkan offscreen + dmabuf export
  + GdkDmabufTexture + GtkPicture presentation path adds **no
  measurable cost** vs the GLArea blit path — including the per-frame
  fence wait, per-frame descriptor sets, per-frame GdkTexture
  wrapping, and per-pass framebuffer creation.
- Idle behavior is clean for both (no frame-clock spinning from the
  Vulkan path's tick-callback redraw scheduling).
- **GLES-mode caveat**: the gles-3.1-renderer branch could not be
  pinned to an actual GLES context on this stack. GTK 4.14's GDK hands
  the GLArea a desktop GL context here regardless of
  `GHOSTTY_OPENGL_API=gles` (that knob's GTK 4.14/4.15 fallback relies
  on GDK preferring GLES, which this GDK doesn't); forcing
  `GDK_DEBUG=gl-disable-gl` broke GTK's own renderer ("No GL API
  allowed" / no window), and capping desktop GL via
  `MESA_GL_VERSION_OVERRIDE=3.0` just produced a GL 3.0 context that
  ghostty correctly rejects. GLES 3.1 mode is a GTK 4.16+ path
  (`GDK_DISABLE=gl-api`) and is already hardware-verified on the Pi
  (GTK 4.22) by the GLES branch itself. On x86 the desktop-GL numbers
  stand in for the GL-family backend.
- Headless-compositor caveats: no real display/vsync pacing (sway's
  headless output has no refresh-driven frame callbacks throttling the
  compositor side), and window-content presentation is measured only
  as far as the compositor's buffer import. Absolute numbers are not
  comparable to a real seat; the *relative* comparison between
  backends in the same session is the point.

## Results — Raspberry Pi CM5, 2026-08-18

The real target. Live seat session: Hyprland (omarchy), 2560x1600
display, GTK 4.22.4, Mesa 26.1.7 (v3d GL / v3dv Vulkan), terminal
174x44 cells. All three candidates ReleaseFast, run in the same
session via the same harness (3 iterations; medians below; CPU% =
ghostty process only). Context per candidate verified from logs:
GLES = `loaded OpenGL ES 3.1` (native v3d), swGL =
`LIBGL_ALWAYS_SOFTWARE=1` llvmpipe desktop GL 4.6.

| Test | vulkan-dmabuf (v3dv) | GLES 3.1 (v3d) | software GL (llvmpipe) |
|---|---|---|---|
| cat 50MB ASCII | **3.84 s** / 111% | 4.74 s / 80% | 9.58 s / 351% |
| cat 200k colored lines | **1.94 s** / 110% | 2.75 s / 78% | 3.29 s / 347% |
| seq 1..2000000 | **2.24 s** / 104% | 3.19 s / 75% | 7.88 s / 333% |
| clear+redraw x400 | 0.32 s / 62% | **0.29 s** / 41% | 0.85 s / 320% |
| RSS after bench | 150 MB | 148 MB | 425 MB |
| idle CPU (5 s) | 0.2% | 0.4% | — |
| V3D GPU BO delta (app running vs not) | 109 MB | 62 MB | n/a (CPU renderer) |

v3dv capability notes (probed on device): Vulkan 1.3.354 on V3D
7.1.10.2; LINEAR modifier supports color attachment + dmabuf export
(max 4096x4096 — a hard width ceiling for this design on >4K
displays); Broadcom UIF modifier also exportable (untried); vertex
SSBOs fully supported (8/stage) — the v3d *GL* driver's
zero-vertex-SSBO limitation does not exist on the Vulkan side, so the
cell_text shader runs unmodified.

### Interpretation

- **Vulkan-dmabuf is 19–30% faster on sustained throughput** than the
  GLES backend on this hardware, at the cost of ~35% more CPU in the
  ghostty process and ~47 MB more GPU memory (exactly the
  triple-buffered 2560x1600 BGRA dmabuf targets, 3 x ~16.4 MB;
  a 2-deep swap chain would nearly halve it).
- The GLES backend's lower CPU + higher wall time is consistent with
  its present path (sRGB re-encode draw + GLArea swapbuffer through
  GTK's GL machinery) blocking the main thread longer per frame:
  frames are more expensive, so fewer render during a flood, and the
  visible-throughput pipeline drains slower even though total CPU work
  is lower.
- clear+redraw (full-screen damage, tiny content) is a wash — both
  hardware backends handle full-frame clears trivially.
- Software GL confirms why any of this matters: 2–3.5x slower with
  all four cores saturated and ~3x the memory. On a Pi this is the
  difference between usable and not.
- Idle is clean everywhere (no frame-clock spinning from the
  tick-callback redraw scheduling).

Caveats: single-window benchmarks; CPU% excludes the compositor
(both hardware paths hand Hyprland a GPU buffer — GLArea via GTK's GL
texture, Vulkan via dmabuf — so compositor-side cost is comparable);
kitty-graphics and custom-shader workloads not benchmarked (the
Vulkan branch doesn't support custom shaders).

## Summary / verdict

**Rendering:** the Vulkan-dmabuf design works end-to-end on the CM5
exactly as designed — offscreen v3dv rendering, LINEAR dmabuf export,
GdkDmabufTexture/GtkPicture presentation through GTK 4.22 and
Hyprland, with correct colors/emoji/transparency and clean resize.

**Performance:** Vulkan-dmabuf is the fastest terminal pipeline on
this hardware (19–30% over GLES on throughput), trading ~35% more
process CPU and ~47 MB more GPU memory. The x86/radv run showed the
same design is at parity with desktop GL on a fast GPU — i.e. the
dmabuf presentation path costs nothing measurable anywhere tested.

**Worth pursuing?** As an experiment: a clear success — the "GTK has
no Vulkan surface" problem is solved cleanly by dmabuf export, and on
the Pi it is measurably the fastest option. As engineering advice for
this hardware: the GLES 3.1 port remains the pragmatic choice — it is
a ~5-patch diff with an upstream path, while the Vulkan backend is a
new backend plus GTK apprt surgery (a permanent fork today), still
missing custom shaders and the inspector, and its throughput edge
buys little in interactive use where both backends are already fluid.
The Vulkan backend becomes the right call if the goals expand beyond
what GL can express (explicit sync/present timing, HDR, or dropping
GL system-wide), or if upstream ever grows interest in a Vulkan
backend — in which case this branch demonstrates the entire shape of
the solution, including the two core-code bugs it flushed out.
