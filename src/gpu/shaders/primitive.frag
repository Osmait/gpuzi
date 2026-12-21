#version 460
#extension GL_EXT_samplerless_texture_functions : require
// Colors arrive with straight alpha and leave multiplied by it.
layout(set = 0, binding = 0) uniform texture2D letters;
layout(set = 0, binding = 1) uniform texture2D pictures;
// From the center of a shape, or from the corner of a glyph.
layout(location = 0) in vec2 local;
layout(location = 1) flat in vec2 half_size;
layout(location = 2) flat in vec4 clip;
layout(location = 3) flat in vec4 parameters;
layout(location = 4) flat in vec4 color;
layout(location = 5) flat in vec4 border_color;
layout(location = 6) flat in uint kind;
layout(location = 0) out vec4 result;

const uint kind_rectangle = 0;
const uint kind_shadow = 1;
const uint kind_letter = 2;

/// Distance from the edge in pixels, negative inside.
float rounded_box(float radius) {
    float fitting = min(radius, min(half_size.x, half_size.y));
    vec2 q = abs(local) - half_size + fitting;
    return length(max(q, 0.0)) + min(max(q.x, q.y), 0.0) - fitting;
}

/// How much of a pixel lies inside an edge at this distance.
float coverage(float distance) {
    return clamp(0.5 - distance, 0.0, 1.0);
}

vec4 multiplied(vec4 straight) {
    return vec4(straight.rgb * straight.a, straight.a);
}

vec4 rectangle() {
    float border_width = parameters.y;
    float distance = rounded_box(parameters.x);
    vec4 body = multiplied(color);
    if (border_width > 0.0) {
        body = mix(multiplied(border_color), body, coverage(distance + border_width));
    }
    return body * coverage(distance);
}

vec4 shadow() {
    float blur = parameters.y;
    // A blurred corner is never sharper than the blur. It also hides the crease that the distance
    // has along the diagonals.
    float distance = rounded_box(max(parameters.x, blur));
    return multiplied(color) * (1.0 - smoothstep(-blur, blur, distance));
}

vec4 letter(ivec2 texel) {
    return multiplied(color) * texelFetch(letters, texel, 0).r;
}

/// Its colors are already multiplied by its own alpha. Its tint, in the border color that a
/// picture does not have, multiplies them: white leaves them as they are.
vec4 picture(ivec2 texel) {
    return texelFetch(pictures, texel, 0) * vec4(border_color.rgb, 1.0) * color.a;
}

vec4 painted() {
    if (kind == kind_rectangle) return rectangle();
    if (kind == kind_shadow) return shadow();
    // The middle of a pixel is half a texel away from every edge.
    ivec2 texel = ivec2(parameters.xy + floor(local));
    return kind == kind_letter ? letter(texel) : picture(texel);
}

void main() {
    vec2 inside = min(gl_FragCoord.xy - clip.xy, clip.zw - gl_FragCoord.xy);
    float visible = coverage(-min(inside.x, inside.y));
    result = painted() * visible;
}
