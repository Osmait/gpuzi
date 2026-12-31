#version 460
#extension GL_EXT_samplerless_texture_functions : require
// How much of a pixel is covered: how many of its samples are marked.
layout(set = 0, binding = 0) uniform utexture2D marks;
layout(push_constant) uniform Constants { ivec2 corner; };
layout(location = 0) out float covered;

void main() {
    ivec4 counts = bitCount(texelFetch(marks, ivec2(gl_FragCoord.xy) + corner, 0));
    covered = float(counts.x + counts.y + counts.z + counts.w) / 128.0;
}
