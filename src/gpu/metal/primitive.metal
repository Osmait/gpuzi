// The shaders of `src/gpu/shaders`, for Metal. They have to draw the same: a change of what is
// drawn goes in the other too, and the reference images of `tests/golden` compare both.
#include <metal_stdlib>
using namespace metal;

// `scene.Primitive`, 64 bytes.
struct Primitive {
    float4 bounds;
    float4 clip;
    float4 parameters;
    uchar4 color;
    uchar4 border_color;
    uint kind;
    // How much smaller each corner is, or the two numbers of the slope of a strip.
    uchar4 name;
};

// What each pixel of a shape reads. Every number here is paid for in all of them, so what has few
// bits goes as it came.
struct Shape {
    float4 position [[position]];
    // From the center of a shape, or from the corner of a glyph.
    float2 local;
    // How far inside of its clip: from the left, the top, the right and the bottom.
    float4 inside [[center_no_perspective]];
    float2 half_size [[flat]];
    float4 parameters [[flat]];
    uint color [[flat]];
    // Of an inner shadow: how far it is moved. Of a pattern: where its stripes go, and which part
    // of the way they are moved. Of a video: its width and its height in texels.
    uint border_color [[flat]];
    // How much smaller each corner is. Of a strip: how much its color changes for each pixel. Of a
    // picture: the bits that say how it is posed.
    uint name [[flat]];
    uint kind [[flat]];
};

constant uint kind_rectangle = 0;
constant uint kind_shadow = 1;
constant uint kind_gradient = 2;
constant uint kind_inner_shadow = 4;
constant uint kind_pattern = 5;
constant uint kind_video = 6;
constant uint kind_letter = 7;
constant uint kind_picture = 8;
constant uint kind_strip = 9;

// Of what is drawn to, and where it starts in the scene. A popup shows a part of it.
struct Viewport {
    float2 size;
    float2 offset;
};

vertex Shape primitive_vertex(uint vertex_index [[vertex_id]],
                              uint instance_index [[instance_id]],
                              constant Viewport &viewport [[buffer(0)]],
                              const device Primitive *primitives [[buffer(1)]]) {
    const device Primitive &shape = primitives[instance_index];
    float4 parameters = shape.parameters;
    float2 corner = float2(vertex_index & 1, vertex_index >> 1);
    float2 half_size = shape.bounds.zw * 0.5;
    float2 origin;
    float2 position;
    // The bits of `Glyph.Name`.
    uint name = as_type<uint>(uchar4(shape.name));
    uint flags = name & 63;
    bool is_posed = shape.kind == kind_picture && flags >= 32;
    float turned = shape.kind < kind_letter ? parameters.z : 0.0;
    if (is_posed) turned = float(name >> 16) * (6.28318531 / 65536.0);
    if (shape.kind >= kind_letter && !is_posed) {
        // From whole pixels and as large as in the atlas, so every pixel gets exactly one texel. A
        // picture that is stretched says its own size, and all the others have the same there.
        origin = floor(shape.bounds.xy + 0.5);
        position = origin + corner * (shape.kind >= kind_picture ? shape.bounds.zw : parameters.zw);
    } else {
        // One more pixel than the shape, for its soft edge.
        float margin = 1.0 + (shape.kind == kind_shadow ? parameters.y : 0.0);
        origin = shape.bounds.xy + half_size;
        // A turned shape gets the upright quad around it.
        float2 reach = half_size + margin;
        float2 turn = abs(float2(cos(turned), sin(turned)));
        reach = float2(turn.x * reach.x + turn.y * reach.y, turn.y * reach.x + turn.x * reach.y);
        position = origin - reach + corner * 2.0 * reach;
    }
    // Nothing is painted outside the clip, so the quad does not need to reach further.
    position = clamp(position, shape.clip.xy - 1.0, shape.clip.zw + 1.0);

    Shape out;
    out.local = position - origin;
    if (turned != 0.0) {
        // Back to the shape as it is before it turns, which is linear, so it can be interpolated.
        float cosine = cos(turned);
        float sine = sin(turned);
        out.local = float2(cosine * out.local.x + sine * out.local.y,
                           cosine * out.local.y - sine * out.local.x);
    }
    // As any other picture, from its corner.
    if (is_posed) out.local += half_size;
    out.half_size = half_size;
    out.inside = float4(position - shape.clip.xy, shape.clip.zw - position);
    out.parameters = parameters;
    out.color = as_type<uint>(uchar4(shape.color));
    out.border_color = as_type<uint>(uchar4(shape.border_color));
    out.name = name;
    out.kind = shape.kind;
    // Up is positive here, and down in Vulkan.
    float2 place = (position - viewport.offset) / viewport.size * 2.0 - 1.0;
    out.position = float4(place.x, -place.y, 0.0, 1.0);
    return out;
}

static float4 color_of(uint bits) {
    return unpack_unorm4x8_to_float(bits);
}

// Distance from the edge in pixels, negative inside.
static float rounded_box(Shape in, float radius) {
    float2 q = abs(in.local) - in.half_size + radius;
    return length(max(q, 0.0)) + min(max(q.x, q.y), 0.0) - radius;
}

// The radius of the corner on this side of a center. None is larger than what fits.
static float corner_of(Shape in, float2 side) {
    // From the top left one and clockwise, eight bits for each.
    uint first = side.y < 0.0 ? (side.x < 0.0 ? 0 : 8) : (side.x < 0.0 ? 24 : 16);
    float reduction = float((in.name >> first) & 255) / 255.0;
    return min(in.parameters.x * (1.0 - reduction), min(in.half_size.x, in.half_size.y));
}

// How much of a pixel lies inside an edge at this distance.
static float coverage(float distance) {
    return clamp(0.5 - distance, 0.0, 1.0);
}

static float4 multiplied(float4 straight) {
    return float4(straight.rgb * straight.a, straight.a);
}

// A wave as tall as the shape. The distance to it is the one along y, made shorter where it is
// steep.
static float4 wave(Shape in) {
    float thickness = in.parameters.w;
    float height = max(in.half_size.y - thickness * 0.5, 0.0);
    float turn = 3.14159265 / max(2.0 * in.half_size.y, 1e-6);
    float along = (in.local.x + in.half_size.x) * turn;
    float slope = height * turn * cos(along);
    float away = abs(in.local.y - height * sin(along)) / sqrt(1.0 + slope * slope);
    float2 outside = abs(in.local) - in.half_size;
    return multiplied(color_of(in.color)) * coverage(max(away - thickness * 0.5, outside.x));
}

static float4 rectangle(Shape in) {
    float border_width = in.parameters.y;
    // Far from every edge, which is nearly all of a large one.
    float2 away = in.half_size - abs(in.local);
    if (min(away.x, away.y) >= max(in.parameters.x, border_width + 0.5)) {
        return multiplied(color_of(in.color));
    }
    float distance = rounded_box(in, corner_of(in, in.local));
    float4 body = multiplied(color_of(in.color));
    if (border_width > 0.0) {
        // Over the inside, as in a box with a gradient, whose border is a shape of its own.
        float4 line = multiplied(color_of(in.border_color));
        body = mix(line + body * (1.0 - line.a), body, coverage(distance + border_width));
    }
    return body * coverage(distance);
}

// From one color to the other, as wide as the shape is along its direction. The other color is
// where a rectangle has the one of its border.
static float4 gradient(Shape in) {
    float2 direction = float2(cos(in.parameters.w), sin(in.parameters.w));
    float reach = dot(in.half_size, abs(direction));
    float part = clamp(dot(in.local, direction) / max(2.0 * reach, 1e-6) + 0.5, 0.0, 1.0);
    float4 body = mix(multiplied(color_of(in.color)), multiplied(color_of(in.border_color)), part);
    return body * coverage(rounded_box(in, corner_of(in, in.local)));
}

// How much of a dash there is here. Each quarter of the edge, from the middle of one side to the
// middle of the next one, has a whole number of them and starts and ends in the middle of one.
static float dash(Shape in) {
    if (in.parameters.w <= 0.0) return 1.0;
    float radius = corner_of(in, in.local);
    float2 straight = in.half_size - radius;
    float2 q = abs(in.local) - straight;
    float bend = radius * 1.57079633;
    float whole = straight.x + bend + straight.y;
    float along;
    if (min(q.x, q.y) > 0.0) along = straight.x + radius * atan2(q.x, q.y);
    // Where both are the same, every device has to choose the same side.
    else if (q.y > q.x + 0.01) along = abs(in.local.x);
    else along = whole - abs(in.local.y);
    float period = whole / max(floor(whole / in.parameters.w + 0.5), 1.0);
    float place = along / period;
    return coverage((abs(place - floor(place + 0.5)) - 0.3) * period);
}

// What is inside the box and not inside of its border, whose corners are ellipses when its sides
// are not equally wide.
static float4 frame(Shape in) {
    // Left, top, right and bottom. A side without border goes out of the box, so that its soft
    // edge does not leave a line there.
    float4 widths = color_of(in.border_color) * in.parameters.y;
    float4 inset = select(widths, float4(-1.0), widths == 0.0);
    float2 low = inset.xy - in.half_size;
    float2 high = in.half_size - inset.zw;
    float2 inner_half = (high - low) * 0.5;
    float2 from_center = in.local - (low + high) * 0.5;
    float2 beside = float2(from_center.x < 0.0 ? inset.x : inset.z,
                           from_center.y < 0.0 ? inset.y : inset.w);
    float2 radius = max(float2(corner_of(in, from_center)) - beside, 0.0);
    float2 q = abs(from_center) - inner_half + radius;
    float inner = max(q.x - radius.x, q.y - radius.y);
    if (min(q.x, q.y) > 0.0 && min(radius.x, radius.y) > 0.0) {
        float near = length(q / radius);
        inner = near * (near - 1.0) / length(q / (radius * radius));
    }
    float outer = coverage(rounded_box(in, corner_of(in, in.local)));
    return multiplied(color_of(in.color)) * outer * (1.0 - coverage(inner)) * dash(in);
}

static float4 shadow(Shape in) {
    float blur = in.parameters.y;
    // A blurred corner is never sharper than the blur. It also hides the crease that the distance
    // has along the diagonals.
    float fitting = min(in.half_size.x, in.half_size.y);
    float distance = rounded_box(in, min(max(corner_of(in, in.local), blur), fitting));
    return multiplied(color_of(in.color)) * (1.0 - smoothstep(-blur, blur, distance));
}

// Inside the box and outside of a smaller one, which has the corners of the box brought in.
static float4 inner_shadow(Shape in) {
    float spread = in.parameters.w;
    float2 at = in.local - float2(as_type<half2>(in.border_color));
    float2 hole = in.half_size - spread;
    // Without blur the edge is as soft as the one of a box.
    float blur = max(in.parameters.y, 0.5);
    float corner = max(corner_of(in, at) - spread, 0.0);
    float radius = clamp(max(corner, in.parameters.y), 0.0, max(min(hole.x, hole.y), 0.0));
    float2 q = abs(at) - hole + radius;
    float distance = length(max(q, 0.0)) + min(max(q.x, q.y), 0.0) - radius;
    float edge = coverage(rounded_box(in, corner_of(in, in.local)));
    return multiplied(color_of(in.color)) * smoothstep(-blur, blur, distance) * edge;
}

// Stripes, or squares when there is no way from one stripe to the next. From the top left corner.
static float4 pattern(Shape in) {
    float2 at = in.local + in.half_size;
    float width = in.parameters.y;
    // Parts of a turn, and of the way to the next stripe.
    float2 stripes = float2(as_type<ushort2>(in.border_color)) / 65536.0;
    float turned = stripes.x * 6.28318531;
    float covered;
    if (in.parameters.w > 0.0) {
        float across = dot(at, float2(-sin(turned), cos(turned)));
        float place = (across - width * 0.5) / in.parameters.w - stripes.y;
        // From the middle of the closest stripe.
        float away = abs(place - floor(place + 0.5)) * in.parameters.w;
        covered = min(coverage(away - width * 0.5), width);
    } else {
        float2 turn = at + width * 0.5;
        // From the closest side, and negative in the first of every two.
        float2 beside = abs(turn - 2.0 * width * floor(turn / (2.0 * width)) - width) - width * 0.5;
        float2 first = clamp(0.5 - beside, 0.0, 1.0);
        covered = mix(1.0 - first.y, first.y, first.x);
    }
    float edge = coverage(rounded_box(in, corner_of(in, in.local)));
    return multiplied(color_of(in.color)) * covered * edge;
}

// Outside of an atlas nothing is drawn, as in Vulkan with its robust access.
static float4 texel_of(texture2d<float> atlas, float2 place) {
    int2 texel = int2(place);
    if (any(texel < 0) || any(uint2(texel) >= uint2(atlas.get_width(), atlas.get_height()))) {
        return float4(0.0);
    }
    return atlas.read(uint2(texel));
}

// A piece of a drawing. When it is even, all of its columns are the first one.
static float4 strip(Shape in, texture2d<float> letters) {
    float2 texel = in.parameters.xy + floor(in.local) * float2(in.parameters.w, 1.0);
    float2 slope = float2(as_type<half2>(in.name));
    float part = clamp(in.parameters.z + dot(in.local, slope), 0.0, 1.0);
    float4 body = mix(multiplied(color_of(in.color)), multiplied(color_of(in.border_color)), part);
    return body * texel_of(letters, texel).r;
}

// Its colors are already multiplied by its own alpha. Its tint, in the border color that a picture
// does not have, multiplies them: white leaves them as they are.
static float4 picture(Shape in, texture2d<float> pictures, float2 texel) {
    float4 tint = float4(color_of(in.border_color).rgb, 1.0);
    return texel_of(pictures, texel) * tint * color_of(in.color).a;
}

// One of another size, from each texel to the next in a straight line. It never reads what is
// beside it in the atlas.
static float4 stretched_picture(Shape in, texture2d<float> pictures) {
    float2 place = in.local * in.parameters.zw / (2.0 * in.half_size) - 0.5;
    float2 part = place - floor(place);
    float2 last = in.parameters.zw - 1.0;
    float2 low = in.parameters.xy + clamp(floor(place), float2(0.0), last);
    float2 high = in.parameters.xy + clamp(floor(place) + 1.0, float2(0.0), last);
    float4 above = mix(picture(in, pictures, low),
                       picture(in, pictures, float2(high.x, low.y)), part.x);
    float4 below = mix(picture(in, pictures, float2(low.x, high.y)),
                       picture(in, pictures, high), part.x);
    return mix(above, below, part.y);
}

// One that is turned or not in whole pixels. A side is only soft at the edge of the image. In the
// others a pixel is of the piece where its middle is.
static float4 posed_picture(Shape in, texture2d<float> pictures) {
    uint bits = (in.name & 63) >> 1;
    float4 beside = float4(in.local, 2.0 * in.half_size - in.local);
    float4 hard = float4(step(float2(0.0), beside.xy), 1.0 - step(float2(0.0), -beside.zw));
    float4 soft = clamp(beside + 0.5, 0.0, 1.0);
    float4 each = select(hard, soft, (uint4(bits) & uint4(1, 2, 4, 8)) != uint4(0));
    return stretched_picture(in, pictures) * min(min(each.x, each.y), min(each.z, each.w));
}

// Of each video, its pixels or how light they are, and then their colors.
struct Videos {
    array<texture2d<float>, 4> lights [[texture(2)]];
    array<texture2d<float>, 4> colors [[texture(6)]];
};

// Not with an index that changes, which a graphics card may not know how to do.
static float4 video_texel(thread const array<texture2d<float>, 4> &all, uint which, uint2 texel) {
    switch (which) {
        case 0: return all[0].read(texel);
        case 1: return all[1].read(texel);
        case 2: return all[2].read(texel);
        default: return all[3].read(texel);
    }
}

// From each texel to the next in a straight line. It never reads what an earlier and larger frame
// left beside this one.
static float4 smooth_video(thread const array<texture2d<float>, 4> &all, uint which, float2 place,
                           float2 size) {
    float2 at = place - 0.5;
    float2 part = at - floor(at);
    float2 last = size - 1.0;
    uint2 low = uint2(clamp(floor(at), float2(0.0), last));
    uint2 high = uint2(clamp(floor(at) + 1.0, float2(0.0), last));
    float4 above = mix(video_texel(all, which, low),
                       video_texel(all, which, uint2(high.x, low.y)), part.x);
    float4 below = mix(video_texel(all, which, uint2(low.x, high.y)),
                       video_texel(all, which, high), part.x);
    return mix(above, below, part.y);
}

// `how` is a `Texels` of `src/gpu/videos.zig`.
static float3 video_color(thread const Videos &videos, uint which, uint how, float2 place,
                          float2 size) {
    float4 first = smooth_video(videos.lights, which, place, size);
    if (how == 0) return first.rgb;
    if (how == 1) return first.bgr;
    // Each color is of two pixels across and two down, from the middle of the left one.
    float2 beside = float2(place.x * 0.5 + 0.25, place.y * 0.5);
    float2 colors = smooth_video(videos.colors, which, beside, floor((size + 1.0) * 0.5)).rg -
                    128.0 / 255.0;
    float light = first.r;
    if ((how & 1u) == 0) {
        light = (light - 16.0 / 255.0) * (255.0 / 219.0);
        colors *= 255.0 / 224.0;
    }
    // How much of the light is red and how much is blue.
    float2 share = how < 4 ? float2(0.299, 0.114)
                 : how < 6 ? float2(0.2126, 0.0722) : float2(0.2627, 0.0593);
    float red = light + 2.0 * (1.0 - share.x) * colors.y;
    float blue = light + 2.0 * (1.0 - share.y) * colors.x;
    float green = (light - share.x * red - share.y * blue) / (1.0 - share.x - share.y);
    return clamp(float3(red, green, blue), 0.0, 1.0);
}

// Light from the numbers of a color, both from zero to one. The curve is the same in both kinds.
static float3 light_of(float3 numbers) {
    float3 bright = pow((numbers + 0.055) / 1.055, float3(2.4));
    return mix(numbers / 12.92, bright, step(float3(0.04045), numbers));
}

static float3 numbers_of(float3 light) {
    float3 seen = saturate(light);
    float3 bright = 1.055 * pow(seen, float3(1.0 / 2.4)) - 0.055;
    return mix(seen * 12.92, bright, step(float3(0.0031308), seen));
}

// The numbers of Display P3 that look as these of sRGB.
static float3 widened(float3 numbers) {
    const float3x3 p3_from_srgb = float3x3(
        float3(0.8224620, 0.0331942, 0.0170826),
        float3(0.1775380, 0.9668058, 0.0723974),
        float3(0.0, 0.0, 0.9105199));
    return numbers_of(p3_from_srgb * light_of(numbers));
}

static float4 video(Shape in, thread const Videos &videos) {
    uint code = uint(in.parameters.y + 0.5);
    float2 box = 2.0 * in.half_size;
    float2 size = float2(as_type<ushort2>(in.border_color));
    float2 seen = size;
    // As much of it as has the shape of the box.
    if (in.parameters.w > 0.0) seen = box / max(box.x / size.x, box.y / size.y);
    float2 place = in.local / box * seen + size * 0.5;
    float edge = coverage(rounded_box(in, corner_of(in, in.local)));
    float3 seen_color = video_color(videos, code & 3u, (code >> 2) & 7u, place, size);
    if (code >= 32u) seen_color = widened(seen_color);
    return float4(seen_color, 1.0) * color_of(in.color).a * edge;
}

static float4 painted(Shape in, texture2d<float> letters, texture2d<float> pictures) {
    // First what nearly every pixel is of. Nobody makes a letter with stripes here, where the whole
    // system has grays.
    if (in.kind == kind_letter) {
        float2 texel = in.parameters.xy + floor(in.local);
        return multiplied(color_of(in.color)) * texel_of(letters, texel).r;
    }
    if (in.kind == kind_rectangle && in.parameters.w <= 0.0) return rectangle(in);
    if (in.kind == kind_shadow) return shadow(in);
    if (in.kind == kind_rectangle) return wave(in);
    if (in.kind == kind_gradient) return gradient(in);
    if (in.kind == kind_inner_shadow) return inner_shadow(in);
    if (in.kind == kind_pattern) return pattern(in);
    if (in.kind < kind_letter) return frame(in);
    if (in.kind == kind_strip) return strip(in, letters);
    if (in.kind == kind_picture && (in.name & 63) > 31) return posed_picture(in, pictures);
    // The middle of a pixel is half a texel away from every edge.
    float2 texel = in.parameters.xy + floor(in.local);
    if (all(2.0 * in.half_size == in.parameters.zw)) return picture(in, pictures, texel);
    return stretched_picture(in, pictures);
}

// How much of a pixel is inside of what the shape is cut with.
static float visible(Shape in) {
    float2 inside = min(in.inside.xy, in.inside.zw);
    return coverage(-min(inside.x, inside.y));
}

// Colors arrive with straight alpha and leave multiplied by it.
fragment float4 primitive_fragment(Shape in [[stage_in]],
                                   texture2d<float> letters [[texture(0)]],
                                   texture2d<float> pictures [[texture(1)]]) {
    return painted(in, letters, pictures) * visible(in);
}

// Of a scene with videos. The driver of a Mac keeps 8 MB more for whoever can paint one.
fragment float4 primitive_fragment_with_videos(Shape in [[stage_in]],
                                               texture2d<float> letters [[texture(0)]],
                                               texture2d<float> pictures [[texture(1)]],
                                               Videos videos) {
    if (in.kind == kind_video) return video(in, videos) * visible(in);
    return painted(in, letters, pictures) * visible(in);
}
