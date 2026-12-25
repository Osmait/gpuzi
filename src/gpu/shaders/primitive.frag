#version 460
#extension GL_EXT_samplerless_texture_functions : require
// Colors arrive with straight alpha and leave multiplied by it.
layout(set = 0, binding = 0) uniform texture2D letters;
layout(set = 0, binding = 1) uniform texture2D pictures;
// Of each video, its pixels or how light they are, and then their colors.
layout(set = 0, binding = 2) uniform texture2D video_lights[4];
layout(set = 0, binding = 3) uniform texture2D video_colors[4];
// From the center of a shape, or from the corner of a glyph.
layout(location = 0) in vec2 local;
layout(location = 1) flat in vec2 half_size;
layout(location = 2) flat in vec4 clip;
layout(location = 3) flat in vec4 parameters;
layout(location = 4) flat in vec4 color;
layout(location = 5) flat in vec4 border_color;
layout(location = 6) flat in uint kind;
// Of each corner, from the top left one and clockwise. None is larger than what fits.
layout(location = 7) flat in vec4 radii;
/// Of a strip: how much its color changes for each pixel. Of an inner shadow: how far it is moved.
/// Of a pattern: where its stripes go, and which part of the way they are moved. Of a picture: the
/// bits that say how it is posed. Of a video: its width and its height in texels.
layout(location = 8) flat in vec2 slope;
#ifdef STRIPES
layout(location = 0, index = 0) out vec4 result;
// How much of what is already there each color covers.
layout(location = 0, index = 1) out vec4 covered;
#else
layout(location = 0) out vec4 result;
#endif

// The app has the numbers of Display P3, and the desktop only knows those of sRGB.
layout(constant_id = 0) const bool narrows = false;

const uint kind_rectangle = 0;
const uint kind_shadow = 1;
const uint kind_gradient = 2;
const uint kind_inner_shadow = 4;
const uint kind_pattern = 5;
const uint kind_video = 6;
const uint kind_letter = 7;
const uint kind_picture = 8;
const uint kind_strip = 9;
const uint kind_striped_letter = 10;

/// Distance from the edge in pixels, negative inside.
float rounded_box(float radius) {
    vec2 q = abs(local) - half_size + radius;
    return length(max(q, 0.0)) + min(max(q.x, q.y), 0.0) - radius;
}

/// The one of these four that belongs to the corner on this side of a center.
float of_corner(vec4 each, vec2 side) {
    vec2 of_top_and_bottom = side.x < 0.0 ? each.xw : each.yz;
    return side.y < 0.0 ? of_top_and_bottom.x : of_top_and_bottom.y;
}

/// How much of a pixel lies inside an edge at this distance.
float coverage(float distance) {
    return clamp(0.5 - distance, 0.0, 1.0);
}

vec4 multiplied(vec4 straight) {
    return vec4(straight.rgb * straight.a, straight.a);
}

/// A wave as tall as the shape. The distance to it is the one along y, made shorter where it is
/// steep.
vec4 wave() {
    float thickness = parameters.w;
    float height = max(half_size.y - thickness * 0.5, 0.0);
    float turn = 3.14159265 / max(2.0 * half_size.y, 1e-6);
    float along = (local.x + half_size.x) * turn;
    float slope_there = height * turn * cos(along);
    float away = abs(local.y - height * sin(along)) / sqrt(1.0 + slope_there * slope_there);
    vec2 outside = abs(local) - half_size;
    return multiplied(color) * coverage(max(away - thickness * 0.5, outside.x));
}

vec4 rectangle() {
    if (parameters.w > 0.0) return wave();
    float border_width = parameters.y;
    float distance = rounded_box(of_corner(radii, local));
    vec4 body = multiplied(color);
    if (border_width > 0.0) {
        // Over the inside, as in a box with a gradient, whose border is a shape of its own.
        vec4 line = multiplied(border_color);
        body = mix(line + body * (1.0 - line.a), body, coverage(distance + border_width));
    }
    return body * coverage(distance);
}

/// From one color to the other, as wide as the shape is along its direction. The other color is
/// where a rectangle has the one of its border.
vec4 gradient() {
    vec2 direction = vec2(cos(parameters.w), sin(parameters.w));
    float reach = dot(half_size, abs(direction));
    float part = clamp(dot(local, direction) / max(2.0 * reach, 1e-6) + 0.5, 0.0, 1.0);
    vec4 body = mix(multiplied(color), multiplied(border_color), part);
    return body * coverage(rounded_box(of_corner(radii, local)));
}

/// How much of a dash there is here. Each quarter of the edge, from the middle of one side to the
/// middle of the next one, has a whole number of them and starts and ends in the middle of one.
float dash() {
    if (parameters.w <= 0.0) return 1.0;
    float radius = of_corner(radii, local);
    vec2 straight = half_size - radius;
    vec2 q = abs(local) - straight;
    float bend = radius * 1.57079633;
    float whole = straight.x + bend + straight.y;
    float along;
    if (min(q.x, q.y) > 0.0) along = straight.x + radius * atan(q.x, q.y);
    // Where both are the same, every device has to choose the same side.
    else if (q.y > q.x + 0.01) along = abs(local.x);
    else along = whole - abs(local.y);
    float period = whole / max(floor(whole / parameters.w + 0.5), 1.0);
    float place = along / period;
    return coverage((abs(place - floor(place + 0.5)) - 0.3) * period);
}

/// What is inside the box and not inside of its border, whose corners are ellipses when its sides
/// are not equally wide.
vec4 frame() {
    // Left, top, right and bottom. A side without border goes out of the box, so that its soft
    // edge does not leave a line there.
    vec4 widths = border_color * parameters.y;
    vec4 inset = mix(widths, vec4(-1.0), equal(widths, vec4(0.0)));
    vec2 low = inset.xy - half_size;
    vec2 high = half_size - inset.zw;
    vec2 inner_half = (high - low) * 0.5;
    vec2 from_center = local - (low + high) * 0.5;
    vec2 beside = vec2(from_center.x < 0.0 ? inset.x : inset.z,
                       from_center.y < 0.0 ? inset.y : inset.w);
    vec2 radius = max(vec2(of_corner(radii, from_center)) - beside, 0.0);
    vec2 q = abs(from_center) - inner_half + radius;
    float inner = max(q.x - radius.x, q.y - radius.y);
    if (min(q.x, q.y) > 0.0 && min(radius.x, radius.y) > 0.0) {
        float near = length(q / radius);
        inner = near * (near - 1.0) / length(q / (radius * radius));
    }
    float outer = coverage(rounded_box(of_corner(radii, local)));
    return multiplied(color) * outer * (1.0 - coverage(inner)) * dash();
}

vec4 shadow() {
    float blur = parameters.y;
    // A blurred corner is never sharper than the blur. It also hides the crease that the distance
    // has along the diagonals.
    float fitting = min(half_size.x, half_size.y);
    float distance = rounded_box(min(max(of_corner(radii, local), blur), fitting));
    return multiplied(color) * (1.0 - smoothstep(-blur, blur, distance));
}

/// Inside the box and outside of a smaller one, which has the corners of the box brought in.
vec4 inner_shadow() {
    float spread = parameters.w;
    vec2 at = local - slope;
    vec2 hole = half_size - spread;
    // Without blur the edge is as soft as the one of a box.
    float blur = max(parameters.y, 0.5);
    float corner = max(of_corner(radii, at) - spread, 0.0);
    float radius = clamp(max(corner, parameters.y), 0.0, max(min(hole.x, hole.y), 0.0));
    vec2 q = abs(at) - hole + radius;
    float distance = length(max(q, 0.0)) + min(max(q.x, q.y), 0.0) - radius;
    float edge = coverage(rounded_box(of_corner(radii, local)));
    return multiplied(color) * smoothstep(-blur, blur, distance) * edge;
}

/// Stripes, or squares when there is no way from one stripe to the next. From the top left corner.
vec4 pattern() {
    vec2 at = local + half_size;
    float width = parameters.y;
    float covered;
    if (parameters.w > 0.0) {
        float across = dot(at, vec2(-sin(slope.x), cos(slope.x)));
        float place = (across - width * 0.5) / parameters.w - slope.y;
        // From the middle of the closest stripe.
        float away = abs(place - floor(place + 0.5)) * parameters.w;
        covered = min(coverage(away - width * 0.5), width);
    } else {
        vec2 turn = at + width * 0.5;
        // From the closest side, and negative in the first of every two.
        vec2 beside = abs(turn - 2.0 * width * floor(turn / (2.0 * width)) - width) - width * 0.5;
        vec2 first = clamp(0.5 - beside, 0.0, 1.0);
        covered = mix(1.0 - first.y, first.y, first.x);
    }
    return multiplied(color) * covered * coverage(rounded_box(of_corner(radii, local)));
}

vec4 letter(ivec2 texel) {
    return multiplied(color) * texelFetch(letters, texel, 0).r;
}

/// Its colors are already multiplied by its own alpha. Its tint, in the border color that a
/// picture does not have, multiplies them: white leaves them as they are.
vec4 picture(ivec2 texel) {
    return texelFetch(pictures, texel, 0) * vec4(border_color.rgb, 1.0) * color.a;
}

/// One of another size, from each texel to the next in a straight line. It never reads what is
/// beside it in the atlas.
vec4 stretched_picture() {
    vec2 place = local * parameters.zw / (2.0 * half_size) - 0.5;
    vec2 part = place - floor(place);
    ivec2 last = ivec2(parameters.zw) - 1;
    ivec2 low = ivec2(parameters.xy) + clamp(ivec2(floor(place)), ivec2(0), last);
    ivec2 high = ivec2(parameters.xy) + clamp(ivec2(floor(place)) + 1, ivec2(0), last);
    vec4 above = mix(picture(low), picture(ivec2(high.x, low.y)), part.x);
    vec4 below = mix(picture(ivec2(low.x, high.y)), picture(high), part.x);
    return mix(above, below, part.y);
}

/// One that is turned or not in whole pixels. A side is only soft at the edge of the image. In the
/// others a pixel is of the piece where its middle is.
vec4 posed_picture() {
    uint bits = uint(slope.x + 0.5) >> 1;
    vec4 beside = vec4(local, 2.0 * half_size - local);
    vec4 hard = vec4(step(vec2(0.0), beside.xy), 1.0 - step(vec2(0.0), -beside.zw));
    vec4 soft = clamp(beside + 0.5, 0.0, 1.0);
    vec4 each = mix(hard, soft, notEqual(uvec4(bits) & uvec4(1, 2, 4, 8), uvec4(0)));
    return stretched_picture() * min(min(each.x, each.y), min(each.z, each.w));
}

/// A piece of a drawing. When it is even, all of its columns are the first one.
vec4 strip() {
    ivec2 texel = ivec2(parameters.xy + floor(local) * vec2(parameters.w, 1.0));
    float part = clamp(parameters.z + dot(local, slope), 0.0, 1.0);
    vec4 body = mix(multiplied(color), multiplied(border_color), part);
    return body * texelFetch(letters, texel, 0).r;
}

/// How much of the red, the green and the blue stripe of this pixel the ink covers.
vec3 stripes() {
    ivec2 texel = ivec2(parameters.xy + floor(local) * vec2(3.0, 1.0));
    return vec3(texelFetch(letters, texel, 0).r,
                texelFetch(letters, texel + ivec2(1, 0), 0).r,
                texelFetch(letters, texel + ivec2(2, 0), 0).r);
}

/// Not with an index that changes, which a graphics card may not know how to do.
vec4 video_texel(uint which, bool is_color, ivec2 texel) {
    if (is_color) {
        if (which == 0) return texelFetch(video_colors[0], texel, 0);
        if (which == 1) return texelFetch(video_colors[1], texel, 0);
        if (which == 2) return texelFetch(video_colors[2], texel, 0);
        return texelFetch(video_colors[3], texel, 0);
    }
    if (which == 0) return texelFetch(video_lights[0], texel, 0);
    if (which == 1) return texelFetch(video_lights[1], texel, 0);
    if (which == 2) return texelFetch(video_lights[2], texel, 0);
    return texelFetch(video_lights[3], texel, 0);
}

/// From each texel to the next in a straight line. It never reads what an earlier and larger frame
/// left beside this one.
vec4 smooth_video(uint which, bool is_color, vec2 place, vec2 size) {
    vec2 at = place - 0.5;
    vec2 part = at - floor(at);
    ivec2 last = ivec2(size) - 1;
    ivec2 low = clamp(ivec2(floor(at)), ivec2(0), last);
    ivec2 high = clamp(ivec2(floor(at)) + 1, ivec2(0), last);
    vec4 above = mix(video_texel(which, is_color, low),
                     video_texel(which, is_color, ivec2(high.x, low.y)), part.x);
    vec4 below = mix(video_texel(which, is_color, ivec2(low.x, high.y)),
                     video_texel(which, is_color, high), part.x);
    return mix(above, below, part.y);
}

/// `how` is a `Texels` of `src/gpu/videos.zig`.
vec3 video_color(uint which, uint how, vec2 place) {
    vec4 first = smooth_video(which, false, place, slope);
    if (how == 0) return first.rgb;
    if (how == 1) return first.bgr;
    // Each color is of two pixels across and two down, from the middle of the left one.
    vec2 beside = vec2(place.x * 0.5 + 0.25, place.y * 0.5);
    vec2 colors = smooth_video(which, true, beside, floor((slope + 1.0) * 0.5)).rg - 128.0 / 255.0;
    float light = first.r;
    if ((how & 1u) == 0) {
        light = (light - 16.0 / 255.0) * (255.0 / 219.0);
        colors *= 255.0 / 224.0;
    }
    // How much of the light is red and how much is blue.
    vec2 share = how < 4 ? vec2(0.299, 0.114) : how < 6 ? vec2(0.2126, 0.0722) : vec2(0.2627, 0.0593);
    float red = light + 2.0 * (1.0 - share.x) * colors.y;
    float blue = light + 2.0 * (1.0 - share.y) * colors.x;
    float green = (light - share.x * red - share.y * blue) / (1.0 - share.x - share.y);
    return clamp(vec3(red, green, blue), 0.0, 1.0);
}

/// Light from the numbers of a color, both from zero to one. The curve is the same in both kinds.
vec3 light_of(vec3 numbers) {
    vec3 bright = pow((numbers + 0.055) / 1.055, vec3(2.4));
    return mix(numbers / 12.92, bright, step(vec3(0.04045), numbers));
}

vec3 numbers_of(vec3 light) {
    vec3 seen = clamp(light, 0.0, 1.0);
    vec3 bright = 1.055 * pow(seen, vec3(1.0 / 2.4)) - 0.055;
    return mix(seen * 12.92, bright, step(vec3(0.0031308), seen));
}

/// The numbers of Display P3 that look as these of sRGB.
vec3 widened(vec3 numbers) {
    const mat3 p3_from_srgb = mat3(0.8224620, 0.0331942, 0.0170826,
                                   0.1775380, 0.9668058, 0.0723974,
                                   0.0, 0.0, 0.9105199);
    return numbers_of(p3_from_srgb * light_of(numbers));
}

/// The other way. What a screen of sRGB cannot show becomes the closest that it can.
vec3 narrowed(vec3 numbers) {
    const mat3 srgb_from_p3 = mat3(1.2249402, -0.0420570, -0.0196376,
                                   -0.2249402, 1.0420570, -0.0786361,
                                   0.0, 0.0, 1.0982736);
    return numbers_of(srgb_from_p3 * light_of(numbers));
}

vec4 video() {
    uint code = uint(parameters.y + 0.5);
    vec2 box = 2.0 * half_size;
    vec2 seen = slope;
    // As much of it as has the shape of the box.
    if (parameters.w > 0.0) seen = box / max(box.x / slope.x, box.y / slope.y);
    vec2 place = local / box * seen + slope * 0.5;
    float edge = coverage(rounded_box(of_corner(radii, local)));
    vec3 seen_color = video_color(code & 3u, (code >> 2) & 7u, place);
    if (code >= 32u) seen_color = widened(seen_color);
    return vec4(seen_color, 1.0) * color.a * edge;
}

vec4 painted() {
    if (kind == kind_rectangle) return rectangle();
    if (kind == kind_shadow) return shadow();
    if (kind == kind_gradient) return gradient();
    if (kind == kind_inner_shadow) return inner_shadow();
    if (kind == kind_pattern) return pattern();
    if (kind == kind_video) return video();
    if (kind < kind_letter) return frame();
    if (kind == kind_strip) return strip();
    // Where the colors cannot be mixed one by one.
    if (kind == kind_striped_letter) return multiplied(color) * dot(stripes(), vec3(1.0 / 3.0));
    if (kind == kind_picture && slope.x > 31.0) return posed_picture();
    // The middle of a pixel is half a texel away from every edge.
    ivec2 texel = ivec2(parameters.xy + floor(local));
    if (kind == kind_letter) return letter(texel);
    return 2.0 * half_size == parameters.zw ? picture(texel) : stretched_picture();
}

void main() {
    vec2 inside = min(gl_FragCoord.xy - clip.xy, clip.zw - gl_FragCoord.xy);
    float visible = coverage(-min(inside.x, inside.y));
#ifdef STRIPES
    if (kind == kind_striped_letter) {
        vec3 ink = stripes();
        covered = vec4(ink, max(ink.r, max(ink.g, ink.b))) * color.a * visible;
        result = vec4(narrows ? narrowed(color.rgb) : color.rgb, 1.0) * covered;
        return;
    }
#endif
    result = painted();
    if (narrows && result.a > 0.0) result.rgb = narrowed(min(result.rgb / result.a, 1.0)) * result.a;
    result *= visible;
#ifdef STRIPES
    covered = vec4(result.a);
#endif
}
