#include "common.glsl"

// The glyph atlases, sampled with texelFetch at integer pixel
// coordinates. We use regular 2D textures rather than rectangle
// textures because GLSL ES has no sampler2DRect; texelFetch with
// unnormalized coordinates is exactly equivalent for our usage
// (nearest filtering, pixel-aligned quads).
layout(binding = 0) uniform sampler2D atlas_grayscale;
layout(binding = 1) uniform sampler2D atlas_color;

// See cell_text.v.glsl for why these are plain inputs
// rather than an interface block.
flat in uint v_atlas;
flat in vec4 v_color;
in vec2 v_tex_coord;
flat in uvec2 v_grid_pos;
flat in uint v_apply_min_contrast;

// The per-cell background colors; see cell_text.v.glsl for why this is
// read in the fragment stage rather than the vertex stage.
layout(binding = 1, std430) readonly buffer bg_cells {
    uint bg_colors[];
};

// Values `atlas` can take.
const uint ATLAS_GRAYSCALE = 0u;
const uint ATLAS_COLOR = 1u;

// Must declare this output for some versions of OpenGL.
layout(location = 0) out vec4 out_FragColor;

void main() {
    bool use_linear_blending = (bools & USE_LINEAR_BLENDING) != 0u;
    bool use_linear_correction = (bools & USE_LINEAR_CORRECTION) != 0u;

    uvec2 grid_size = unpack2u16(grid_size_packed_2u16);

    // Load the cell's background color, always linearized, to
    // make it easier to handle minimum contrast calculations.
    vec4 bg_color = load_color(
            unpack4u8(bg_colors[v_grid_pos.y * grid_size.x + v_grid_pos.x]),
            true
        );
    // Blend it with the global bg color
    vec4 global_bg = load_color(
            unpack4u8(bg_color_packed_4u8),
            true
        );
    bg_color += global_bg * vec4(1.0 - bg_color.a);

    // Our input color is always linear.
    vec4 in_color = v_color;

    // If we have a minimum contrast, we need to check if we need to
    // change the color of the text to ensure it has enough contrast
    // with the background. The vertex shader precomputed whether this
    // applies (it is skipped for some glyphs and for cursor colors).
    if (v_apply_min_contrast != 0u) {
        // Ensure our minimum contrast
        in_color = contrasted_color(min_contrast, in_color, bg_color);
    }

    switch (v_atlas) {
        default:
        case ATLAS_GRAYSCALE:
        {
            vec4 color = in_color;

            // If we're not doing linear blending, then we need to
            // re-apply the gamma encoding to our color manually.
            //
            // Since the alpha is premultiplied, we need to divide
            // it out before unlinearizing and re-multiply it after.
            if (!use_linear_blending) {
                color.rgb /= vec3(color.a);
                color = unlinearize(color);
                color.rgb *= vec3(color.a);
            }

            // Fetch our alpha mask for this pixel.
            float a = texelFetch(atlas_grayscale, ivec2(v_tex_coord), 0).r;

            // Linear blending weight correction corrects the alpha value to
            // produce blending results which match gamma-incorrect blending.
            if (use_linear_correction) {
                // Short explanation of how this works:
                //
                // We get the luminances of the foreground and background colors,
                // and then unlinearize them and perform blending on them. This
                // gives us our desired luminance, which we derive our new alpha
                // value from by mapping the range [bg_l, fg_l] to [0, 1], since
                // our final blend will be a linear interpolation from bg to fg.
                //
                // This yields virtually identical results for grayscale blending,
                // and very similar but non-identical results for color blending.
                vec4 bg = bg_color;
                float fg_l = luminance(color.rgb);
                float bg_l = luminance(bg.rgb);
                // To avoid numbers going haywire, we don't apply correction
                // when the bg and fg luminances are within 0.001 of each other.
                if (abs(fg_l - bg_l) > 0.001) {
                    float blend_l = linearize(unlinearize(fg_l) * a + unlinearize(bg_l) * (1.0 - a));
                    a = clamp((blend_l - bg_l) / (fg_l - bg_l), 0.0, 1.0);
                }
            }

            // Multiply our whole color by the alpha mask.
            // Since we use premultiplied alpha, this is
            // the correct way to apply the mask.
            color *= a;

            out_FragColor = color;
            return;
        }

        case ATLAS_COLOR:
        {
            // For now, we assume that color glyphs
            // are already premultiplied linear colors.
            vec4 color = texelFetch(atlas_color, ivec2(v_tex_coord), 0);

            // If we are doing linear blending, we can return this right away.
            if (use_linear_blending) {
                out_FragColor = color;
                return;
            }

            // Otherwise we need to unlinearize the color. Since the alpha is
            // premultiplied, we need to divide it out before unlinearizing.
            color.rgb /= vec3(color.a);
            color = unlinearize(color);
            color.rgb *= vec3(color.a);

            out_FragColor = color;
            return;
        }
    }
}
