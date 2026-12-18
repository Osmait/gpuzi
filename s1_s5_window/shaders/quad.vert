#version 460
layout(location = 0) in vec4 rect;
layout(location = 1) in vec4 color;
layout(location = 2) in vec4 border_color;
layout(location = 3) in vec4 shape; // radius, border width, shadow blur, unused
layout(push_constant) uniform Push { vec2 viewport; } push;
layout(location = 0) out vec2 local;
layout(location = 1) flat out vec2 half_size;
layout(location = 2) flat out vec4 out_color;
layout(location = 3) flat out vec4 out_border;
layout(location = 4) flat out vec4 out_shape;

void main() {
    vec2 corner = vec2(gl_VertexIndex & 1, gl_VertexIndex >> 1) * 2.0 - 1.0;
    half_size = rect.zw * 0.5;
    float margin = shape.z > 0.0 ? shape.z * 2.0 : 0.0;
    local = corner * (half_size + margin);
    vec2 position = rect.xy + half_size + local;
    gl_Position = vec4(position / push.viewport * 2.0 - 1.0, 0.0, 1.0);
    out_color = color;
    out_border = border_color;
    out_shape = shape;
}
