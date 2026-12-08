shader_type spatial;
render_mode unshaded, cull_front, blend_mix, depth_draw_opaque;

uniform sampler2D video_tex : source_color, filter_linear;
uniform sampler2D alpha_tex : source_color, filter_linear;
uniform float convergence_offset : hint_range(-0.05, 0.05) = 0.0;
uniform vec2 left_eye_offset = vec2(0.0);
uniform vec2 right_eye_offset = vec2(0.0);
uniform bool swap_stereo_eyes = false;
uniform float view_zoom : hint_range(0.7, 2.5) = 1.0;
uniform float screen_height_offset : hint_range(-0.15, 0.15) = 0.0;
uniform int stereo_mode = 1;
uniform int alpha_mode = 0;
uniform float deovr_pack_scale : hint_range(0.1, 1.0) = 0.40;
uniform float deovr_padding_px : hint_range(0.0, 512.0) = 0.0;
uniform float external_alpha_multiplier : hint_range(0.0, 4.0) = 2.0;
uniform bool fisheye_projection = false;

varying vec3 local_vertex;

void vertex() {
    local_vertex = VERTEX;
}

vec2 equirectangular_uv(vec3 vertex) {
    vec3 direction = normalize(vertex);
    float azimuth = atan(-direction.x, direction.y);
    float elevation = asin(clamp(direction.z, -1.0, 1.0));
    return vec2(
        azimuth / 3.14159265359 + 0.5,
        elevation / 3.14159265359 + 0.5
    );
}

vec2 fisheye_uv(vec3 vertex) {
    vec3 direction = normalize(vertex);
    float planar_length = length(vec2(direction.x, direction.z));
    vec2 planar_direction = planar_length > 0.00001
        ? vec2(-direction.x, direction.z) / planar_length
        : vec2(0.0);
    float angle = acos(clamp(direction.y, -1.0, 1.0));
    float radius = clamp(angle / (3.14159265359 * 0.5), 0.0, 1.0);
    return clamp(
        vec2(0.5) + planar_direction * radius * 0.5,
        vec2(0.0),
        vec2(1.0)
    );
}

float sample_deovr_corner_alpha(vec2 eye_uv, float eye) {
    ivec2 size_pixels = textureSize(video_tex, 0);
    float overlay = floor(float(size_pixels.y) * deovr_pack_scale * 0.5) * 2.0;
    float half_overlay = overlay * 0.5;
    float width_pixels = float(size_pixels.x);
    float height_pixels = float(size_pixels.y);
    float x_mid = width_pixels * 0.5 - overlay * 0.5;
    float x_left = deovr_padding_px;
    float x_right = width_pixels - deovr_padding_px - half_overlay;
    float y_top = deovr_padding_px;
    float y_bottom = height_pixels - deovr_padding_px - half_overlay;

    vec2 sample_pixel;
    if (eye < 0.5) {
        sample_pixel.x = x_mid + eye_uv.x * overlay;
        sample_pixel.y = eye_uv.y < 0.5
            ? y_bottom + eye_uv.y * overlay
            : y_top + (eye_uv.y - 0.5) * overlay;
    } else {
        float source_x = eye_uv.x < 0.5
            ? x_right + eye_uv.x * overlay
            : x_left + (eye_uv.x - 0.5) * overlay;
        float source_y = eye_uv.y < 0.5
            ? y_bottom + eye_uv.y * overlay
            : y_top + (eye_uv.y - 0.5) * overlay;
        sample_pixel = vec2(source_x, source_y);
    }

    return texture(video_tex, sample_pixel / vec2(float(size_pixels.x), float(size_pixels.y))).r;
}

void fragment() {
    vec2 view_uv = alpha_mode == 3 || fisheye_projection
        ? fisheye_uv(local_vertex)
        : equirectangular_uv(local_vertex);
    float display_eye = VIEW_INDEX == 0 ? 0.0 : 1.0;
    float eye = swap_stereo_eyes ? 1.0 - display_eye : display_eye;
    view_uv = (view_uv - vec2(0.5)) / view_zoom + vec2(0.5);
    view_uv.y += screen_height_offset;
    view_uv.x += display_eye < 0.5 ? convergence_offset : -convergence_offset;
    view_uv += display_eye < 0.5 ? left_eye_offset : right_eye_offset;
    bool uv_is_visible = all(greaterThanEqual(view_uv, vec2(0.0)))
        && all(lessThanEqual(view_uv, vec2(1.0)));
    vec2 sampled_uv = clamp(view_uv, vec2(0.0), vec2(1.0));

    vec2 color_origin = vec2(0.0);
    vec2 color_scale = vec2(1.0);
    vec2 alpha_origin = vec2(0.0);
    vec2 alpha_scale = vec2(1.0);

    if (alpha_mode == 1) {
        color_scale.y = 0.5;
        alpha_origin.y = 0.5;
        alpha_scale.y = 0.5;
    } else if (alpha_mode == 2) {
        color_scale.x = 0.5;
        alpha_origin.x = 0.5;
        alpha_scale.x = 0.5;
    }

    vec2 stereo_origin = color_origin;
    vec2 stereo_scale = color_scale;
    if (stereo_mode == 1) {
        stereo_origin.x += color_scale.x * eye * 0.5;
        stereo_scale.x *= 0.5;
    } else if (stereo_mode == 2) {
        stereo_origin.y += color_scale.y * eye * 0.5;
        stereo_scale.y *= 0.5;
    }

    vec3 color = texture(video_tex, stereo_origin + sampled_uv * stereo_scale).rgb;
    float opacity = 1.0;
    if (alpha_mode == 1 || alpha_mode == 2) {
        vec2 matte_origin = alpha_origin;
        vec2 matte_scale = alpha_scale;
        if (stereo_mode == 1) {
            matte_origin.x += alpha_scale.x * eye * 0.5;
            matte_scale.x *= 0.5;
        } else if (stereo_mode == 2) {
            matte_origin.y += alpha_scale.y * eye * 0.5;
            matte_scale.y *= 0.5;
        }
        opacity = texture(video_tex, matte_origin + sampled_uv * matte_scale).r;
    } else if (alpha_mode == 3) {
        opacity = sample_deovr_corner_alpha(sampled_uv, eye);
    } else if (alpha_mode == 4) {
        vec2 external_origin = vec2(0.0);
        vec2 external_scale = vec2(1.0);
        if (stereo_mode == 1) {
            external_origin.x = eye * 0.5;
            external_scale.x = 0.5;
        } else if (stereo_mode == 2) {
            external_origin.y = eye * 0.5;
            external_scale.y = 0.5;
        }
        vec3 mask_color = texture(alpha_tex, external_origin + sampled_uv * external_scale).rgb;
        opacity = clamp(
            (mask_color.r + mask_color.g + mask_color.b) * external_alpha_multiplier,
            0.0,
            1.0
        );
    }

    ALBEDO = color;
    ALPHA = uv_is_visible ? opacity : 0.0;
}
