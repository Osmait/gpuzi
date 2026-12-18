#version 460
#extension GL_GOOGLE_include_directive : require
#include "primitive.glsl"
layout(push_constant) uniform Constants { vec2 viewport; };
layout(location = 0) in vec4 rect;
layout(location = 1) in vec4 color_in;
#if defined(DYNAMIC) || KIND == 0
layout(location = 2) in vec4 border_in;
layout(location = 3) in vec4 shape_in;
layout(location = 0) out vec2 local;
layout(location = 1) flat out vec2 half_size;
layout(location = 2) flat out vec4 border_color;
layout(location = 3) flat out vec4 shape;
#endif
#if defined(COMPACT)
#define uv_in border_in
#define kind_in shape_in.wwww
#elif defined(DYNAMIC)
layout(location = 5) in vec4 kind_in;
#endif
#if (defined(DYNAMIC) && !defined(COMPACT)) || KIND == 1
layout(location = 4) in vec4 uv_in;
#endif
#if defined(DYNAMIC) || KIND == 1
layout(location = 4) out vec2 uv;
#endif
#ifdef DYNAMIC
layout(location = 5) flat out int kind;
#endif
layout(location = 6) flat out vec4 color;

void main() {
    vec2 corner = vec2(gl_VertexIndex & 1, gl_VertexIndex >> 1);
    float margin = 0.0;
    color = color_in;
#ifdef DYNAMIC
    kind = int(kind_in.x);
#endif
#if defined(DYNAMIC) || KIND == 0
    if (!IS_GLYPH) margin = 1.0 + shape_in.z * 2.0;
#endif
    vec2 size = rect.zw;
    vec2 position = rect.xy - margin + corner * (size + 2.0 * margin);
#if defined(DYNAMIC) || KIND == 0
    half_size = size * 0.5;
    local = position - rect.xy - half_size;
    border_color = border_in;
    shape = shape_in;
#endif
#if defined(DYNAMIC) || KIND == 1
    uv = mix(uv_in.xy, uv_in.zw, corner);
#endif
    gl_Position = vec4(position / viewport * 2.0 - 1.0, 0.0, 1.0);
}
