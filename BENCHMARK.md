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

## Results

*(pending on-hardware runs — this section is filled in by the
benchmark runs; see the summary table below)*

## Summary / verdict

*(pending)*
