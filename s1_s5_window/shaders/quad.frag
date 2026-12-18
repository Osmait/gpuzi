#version 460
layout(location = 0) in vec2 local;
layout(location = 1) flat in vec2 half_size;
layout(location = 2) flat in vec4 color;
layout(location = 3) flat in vec4 border_color;
layout(location = 4) flat in vec4 shape;
layout(location = 0) out vec4 result;

float rounded_box(vec2 point, vec2 extent, float radius) {
    vec2 q = abs(point) - extent + radius;
    return length(max(q, 0.0)) + min(max(q.x, q.y), 0.0) - radius;
}

void main() {
    float distance = rounded_box(local, half_size, shape.x);
    float fill = clamp(0.5 - distance, 0.0, 1.0);
    float inner = clamp(0.5 - (distance + shape.y), 0.0, 1.0);
    vec4 body = mix(border_color, color, shape.y > 0.0 ? inner : 1.0);
    float shadow = shape.z > 0.0 ? 0.5 * (1.0 - smoothstep(-shape.z, shape.z * 2.0, distance)) : 0.0;
    float alpha = body.a * fill;
    // Premultiplied: the body over its own shadow.
    result = vec4(body.rgb * alpha, alpha + shadow * (1.0 - alpha));
}
