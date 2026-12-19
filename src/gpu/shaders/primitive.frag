#version 460
// Colors arrive with straight alpha and leave multiplied by it.
layout(location = 0) in vec2 local;
layout(location = 1) flat in vec2 half_size;
layout(location = 2) flat in vec4 clip;
layout(location = 3) flat in vec4 parameters;
layout(location = 4) flat in vec4 color;
layout(location = 5) flat in vec4 border_color;
layout(location = 6) flat in uint kind;
layout(location = 0) out vec4 result;

const uint kind_shadow = 1;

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

void main() {
    vec2 inside = min(gl_FragCoord.xy - clip.xy, clip.zw - gl_FragCoord.xy);
    float visible = coverage(-min(inside.x, inside.y));
    result = (kind == kind_shadow ? shadow() : rectangle()) * visible;
}
