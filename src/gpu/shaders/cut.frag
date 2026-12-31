#version 460
// Which of the 128 samples of a pixel are inside of a part of a line: one bit for each, and what is
// already there is kept. They are the ones of `pieces.zig`: 16 rows of 8, each row moved to a side.
layout(location = 0) flat in vec4 across;
layout(location = 1) flat in vec4 down;
layout(location = 2) flat in vec4 start;
layout(location = 0) out uvec4 marks;

const float shifts[16] = float[](
    0.03125, 0.53125, 0.28125, 0.78125, 0.15625, 0.65625, 0.40625, 0.90625,
    0.09375, 0.59375, 0.34375, 0.84375, 0.21875, 0.71875, 0.46875, 0.96875
);
const float far = 1e9;

void main() {
    vec2 pixel = floor(gl_FragCoord.xy);
    vec4 corner = across * pixel.x + down * pixel.y + start;
    vec4 inverse = 1.0 / across;
    bvec4 is_left = greaterThan(across, vec4(0.0));
    bvec4 is_right = lessThan(across, vec4(0.0));
    uvec4 is_flat = uvec4(equal(across, vec4(0.0)));
    marks = uvec4(0);
    for (int row = 0; row < 16; row++) {
        vec4 inside = corner + down * ((row + 0.5) / 16.0);
        if ((is_flat & uvec4(lessThan(inside, vec4(0.0)))) != uvec4(0)) continue;
        // Where the row meets each edge, from the left of the pixel.
        vec4 place = -inside * inverse;
        vec4 lefts = mix(vec4(-far), place, is_left);
        vec4 rights = mix(vec4(far), place, is_right);
        float left = max(max(lefts.x, lefts.y), max(lefts.z, lefts.w));
        float right = min(min(rights.x, rights.y), min(rights.z, rights.w));
        int from = int(clamp(ceil(left * 8.0 - shifts[row]), 0.0, 8.0));
        int until = int(clamp(ceil(right * 8.0 - shifts[row]), 0.0, 8.0));
        if (until <= from) continue;
        uint samples = ((1u << until) - 1u) & ~((1u << from) - 1u);
        marks[row >> 2] |= samples << ((row & 3) * 8);
    }
}
