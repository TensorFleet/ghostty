#include "common.glsl"

// The position of the glyph in the texture (x, y)
layout(location = 0) in uvec2 glyph_pos;

// The size of the glyph in the texture (w, h)
layout(location = 1) in uvec2 glyph_size;

// The left and top bearings for the glyph (x, y)
layout(location = 2) in ivec2 bearings;

// The grid coordinates (x, y) where x < columns and y < rows
layout(location = 3) in uvec2 grid_pos;

// The color of the rendered text glyph.
layout(location = 4) in uvec4 color;

// Which atlas this glyph is in.
layout(location = 5) in uint atlas;

// Misc glyph properties.
layout(location = 6) in uint glyph_bools;

// Values `atlas` can take.
const uint ATLAS_GRAYSCALE = 0u;
const uint ATLAS_COLOR = 1u;

// Masks for the `glyph_bools` attribute
const uint NO_MIN_CONTRAST = 1u;
const uint IS_CURSOR_GLYPH = 2u;

// NOTE: We use plain vertex outputs rather than an interface block
// because input/output blocks aren't core in GLSL ES 3.10 (they need
// EXT_shader_io_blocks), and this source must compile as both GLSL
// 430 core and GLSL ES 3.10.
flat out uint v_atlas;
flat out vec4 v_color;
out vec2 v_tex_coord;

// The grid cell this glyph belongs to; the fragment shader uses it to
// load the cell's background color from the bg_cells storage buffer.
//
// The background color read used to live in this (vertex) stage, but
// vertex-stage storage buffer support is optional: both GL 4.3 and
// GLES 3.1 permit GL_MAX_VERTEX_SHADER_STORAGE_BLOCKS == 0, and Mesa's
// v3d driver (Raspberry Pi 4/5) really does report 0 for the vertex
// stage while fully supporting fragment-stage storage buffers (which
// cell_bg.f.glsl already requires). So the read now happens in the
// fragment stage on all hardware.
flat out uvec2 v_grid_pos;

// Whether the fragment shader should apply minimum-contrast adjustment
// to v_color against the cell background. Non-zero only when a minimum
// contrast is configured, the glyph allows it, and the color was not
// replaced by the cursor color below (matching the original order of
// operations: min contrast first, cursor color override second).
flat out uint v_apply_min_contrast;

void main() {
    uvec2 cursor_pos = unpack2u16(cursor_pos_packed_2u16);
    bool cursor_wide = (bools & CURSOR_WIDE) != 0u;
    bool use_linear_blending = (bools & USE_LINEAR_BLENDING) != 0u;

    // Convert the grid x, y into world space x, y by accounting for cell size
    vec2 cell_pos = cell_size * vec2(grid_pos);

    int vid = gl_VertexID;

    // We use a triangle strip with 4 vertices to render quads,
    // so we determine which corner of the cell this vertex is in
    // based on the vertex ID.
    //
    //   0 --> 1
    //   |   .'|
    //   |  /  |
    //   | L   |
    //   2 --> 3
    //
    // 0 = top-left  (0, 0)
    // 1 = top-right (1, 0)
    // 2 = bot-left  (0, 1)
    // 3 = bot-right (1, 1)
    vec2 corner;
    corner.x = float(vid == 1 || vid == 3);
    corner.y = float(vid == 2 || vid == 3);

    v_atlas = atlas;
    v_grid_pos = grid_pos;

    //              === Grid Cell ===
    //      +X
    // 0,0--...->
    //   |
    //   . offset.x = bearings.x
    // +Y.               .|.
    //   .               | |
    //   |   cell_pos -> +-------+   _.
    //   v             ._|       |_. _|- offset.y = cell_size.y - bearings.y
    //                 | | .###. | |
    //                 | | #...# | |
    //   glyph_size.y -+ | ##### | |
    //                 | | #.... | +- bearings.y
    //                 |_| .#### | |
    //                   |       |_|
    //                   +-------+
    //                     |_._|
    //                       |
    //                  glyph_size.x
    //
    // In order to get the top left of the glyph, we compute an offset based on
    // the bearings. The Y bearing is the distance from the bottom of the cell
    // to the top of the glyph, so we subtract it from the cell height to get
    // the y offset. The X bearing is the distance from the left of the cell
    // to the left of the glyph, so it works as the x offset directly.

    vec2 size = vec2(glyph_size);
    vec2 offset = vec2(bearings);

    offset.y = cell_size.y - offset.y;

    // Calculate the final position of the cell which uses our glyph size
    // and glyph offset to create the correct bounding box for the glyph.
    cell_pos = cell_pos + size * corner + offset;
    gl_Position = projection_matrix * vec4(cell_pos.x, cell_pos.y, 0.0f, 1.0f);

    // Calculate the texture coordinate in pixels. This is NOT normalized
    // (between 0.0 and 1.0), and does not need to be, since the texture will
    // be sampled with pixel coordinate mode.
    v_tex_coord = vec2(glyph_pos) + vec2(glyph_size) * corner;

    // Get our color. We always fetch a linearized version to
    // make it easier to handle minimum contrast calculations.
    v_color = load_color(color, true);

    // Check if current position is under cursor (including wide cursor)
    bool is_cursor_pos = ((grid_pos.x == cursor_pos.x) || (cursor_wide && (grid_pos.x == (cursor_pos.x + 1u)))) && (grid_pos.y == cursor_pos.y);

    // If this cell is the cursor cell, but we're not processing
    // the cursor glyph itself, then we need to change the color.
    bool cursor_color_override = (glyph_bools & IS_CURSOR_GLYPH) == 0u && is_cursor_pos;
    if (cursor_color_override) {
        v_color = load_color(unpack4u8(cursor_color_packed_4u8), use_linear_blending);
    }

    // If we have a minimum contrast, the fragment shader needs to check
    // the color against the cell's background color (which it loads from
    // the bg_cells storage buffer).
    v_apply_min_contrast = uint(
            min_contrast > 1.0f &&
                (glyph_bools & NO_MIN_CONTRAST) == 0u &&
                !cursor_color_override
        );
}
