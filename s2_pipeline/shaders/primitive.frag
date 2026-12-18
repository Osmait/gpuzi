#version 460
#extension GL_GOOGLE_include_directive : require
#include "primitive.glsl"
layout(set = 0, binding = 0) uniform sampler2D atlas;
#if defined(DYNAMIC) || KIND == 0
layout(location = 0) in vec2 local;
layout(location = 1) flat in vec2 half_size;
layout(location = 2) flat in vec4 border_color;
layout(location = 3) flat in vec4 shape;
#endif
#if defined(DYNAMIC) || KIND == 1
layout(location = 4) in vec2 uv;
#endif
#ifdef DYNAMIC
layout(location = 5) flat in int kind;
#endif
layout(location = 6) flat in vec4 color;
layout(location = 0) out vec4 result;

#if defined(DYNAMIC) || KIND == 0
float rounded_box(vec2 point, vec2 extent, float radius) {
    vec2 q = abs(point) - extent + radius;
    return length(max(q, 0.0)) + min(max(q.x, q.y), 0.0) - radius;
}

vec4 rectangle() {
    float distance = rounded_box(local, half_size, shape.x);
    float fill = clamp(0.5 - distance, 0.0, 1.0);
    float inner = clamp(0.5 - (distance + shape.y), 0.0, 1.0);
    vec4 body = mix(border_color, color, shape.y > 0.0 ? inner : 1.0);
    float shadow = shape.z > 0.0 ? 0.5 * (1.0 - smoothstep(-shape.z, shape.z * 2.0, distance)) : 0.0;
    float alpha = body.a * fill;
    return vec4(body.rgb * alpha, alpha + shadow * (1.0 - alpha));
}
#endif

#if defined(DYNAMIC) || KIND == 1
vec4 glyph() {
    // No derivatives: the branch of the single pipeline must stay well defined.
    float alpha = color.a * textureLod(atlas, uv, 0.0).r;
    return vec4(color.rgb * alpha, alpha);
}
#endif

void main() {
#ifdef DYNAMIC
    result = IS_GLYPH ? glyph() : rectangle();
#elif KIND == 1
    result = glyph();
#else
    result = rectangle();
#endif
}
