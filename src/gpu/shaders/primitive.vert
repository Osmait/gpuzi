#version 460
// One quad per instance. The fields are those of `scene.Primitive`, in the same order.
// The image may start somewhere in the scene, as the one of a popup does.
layout(push_constant) uniform Constants { vec2 viewport; vec2 offset; };
layout(location = 0) in vec4 bounds;
layout(location = 1) in vec4 clip;
layout(location = 2) in vec4 parameters;
layout(location = 3) in vec4 color;
layout(location = 4) in vec4 border_color;
layout(location = 5) in uint kind;
layout(location = 6) in vec4 reductions;

layout(location = 0) out vec2 local;
layout(location = 1) flat out vec2 half_size;
layout(location = 2) flat out vec4 clip_out;
layout(location = 3) flat out vec4 parameters_out;
layout(location = 4) flat out vec4 color_out;
layout(location = 5) flat out vec4 border_color_out;
layout(location = 6) flat out uint kind_out;
layout(location = 7) flat out vec4 radii;
layout(location = 8) flat out vec2 slope;

const uint kind_shadow = 1;
const uint kind_inner_shadow = 4;
const uint kind_letter = 5;
const uint kind_picture = 6;

void main() {
    vec2 corner = vec2(gl_VertexIndex & 1, gl_VertexIndex >> 1);
    half_size = bounds.zw * 0.5;
    vec2 origin;
    vec2 position;
    if (kind >= kind_letter) {
        // From whole pixels and as large as in the atlas, so every pixel gets exactly one texel. A
        // picture that is stretched says its own size, and all the others have the same there.
        origin = floor(bounds.xy + 0.5);
        bool is_own_size = kind >= kind_picture;
        position = origin + corner * (is_own_size ? bounds.zw : parameters.zw);
    } else {
        // One more pixel than the shape, for its soft edge.
        float margin = 1.0 + (kind == kind_shadow ? parameters.y : 0.0);
        origin = bounds.xy + half_size;
        // A turned shape gets the upright quad around it.
        vec2 reach = half_size + margin;
        vec2 turn = abs(vec2(cos(parameters.z), sin(parameters.z)));
        reach = vec2(turn.x * reach.x + turn.y * reach.y, turn.y * reach.x + turn.x * reach.y);
        position = origin - reach + corner * 2.0 * reach;
    }
    // Nothing is painted outside the clip, so the quad does not need to reach further.
    position = clamp(position, clip.xy - 1.0, clip.zw + 1.0);

    local = position - origin;
    if (kind < kind_letter && parameters.z != 0.0) {
        // Back to the shape as it is before it turns, which is linear, so it can be interpolated.
        float cosine = cos(parameters.z);
        float sine = sin(parameters.z);
        local = vec2(cosine * local.x + sine * local.y, cosine * local.y - sine * local.x);
    }
    clip_out = clip - offset.xyxy;
    parameters_out = parameters;
    color_out = color;
    border_color_out = border_color;
    kind_out = kind;
    // Of a letter it is not one, and nobody reads it. The bytes of a strip are two numbers, and so
    // is the border color of an inner shadow.
    slope = unpackHalf2x16(packUnorm4x8(kind == kind_inner_shadow ? border_color : reductions));
    radii = min(parameters.x * (1.0 - reductions), vec4(min(half_size.x, half_size.y)));
    gl_Position = vec4((position - offset) / viewport * 2.0 - 1.0, 0.0, 1.0);
}
