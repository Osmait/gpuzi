#version 460
// One quad per instance, around a part of a line. The fields are those of `cuts.Cut`.
layout(push_constant) uniform Constants { vec2 size; vec2 corner; };
layout(location = 0) in vec4 first_two;
layout(location = 1) in vec4 last_two;
layout(location = 2) in uvec4 bounds;

// Of each edge, how far inside a point is: `across * x + down * y + start`, not in pixels.
layout(location = 0) flat out vec4 across;
layout(location = 1) flat out vec4 down;
layout(location = 2) flat out vec4 start;

void main() {
    vec2 corners[4] = vec2[](first_two.xy, first_two.zw, last_two.xy, last_two.zw);
    vec2 least = min(min(corners[0], corners[1]), min(corners[2], corners[3]));
    vec2 most = max(max(corners[0], corners[1]), max(corners[2], corners[3]));
    vec2 one = corners[2] - corners[0];
    vec2 other = corners[3] - corners[1];
    // They may go around either way.
    float way = one.x * other.y - one.y * other.x < 0.0 ? -1.0 : 1.0;
    for (int index = 0; index < 4; index++) {
        vec2 from = corners[index] + corner;
        vec2 along = corners[(index + 1) & 3] - corners[index];
        across[index] = -along.y * way;
        down[index] = along.x * way;
        start[index] = -(across[index] * from.x + down[index] * from.y);
    }
    // Whole pixels, so that each one where some sample may be inside is painted.
    least = max(floor(least), vec2(bounds.xy));
    most = max(min(ceil(most), vec2(bounds.zw)), least);
    vec2 place = mix(least, most, vec2(gl_VertexIndex & 1, gl_VertexIndex >> 1)) + corner;
    gl_Position = vec4(place / size * 2.0 - 1.0, 0.0, 1.0);
}
