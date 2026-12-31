//! How the shapes of an SVG look: colors, the properties that a tag says or takes from the one
//! around it, and the rules of a style sheet.

const std = @import("std");
const stdx = @import("stdx");
const edges = @import("edges.zig");
const text = @import("svg_text.zig");
const Scanner = text.Scanner;
const Tag = text.Tag;

pub const Error = error{ Damaged, Unsupported, TooLarge };

/// Red, green, blue and alpha, not multiplied.
pub const Color = [4]u8;

pub const black: Color = .{ 0, 0, 0, 255 };

pub const Paint = union(enum) {
    none,
    /// The one of the property `color`.
    current,
    color: Color,
    /// The name of a gradient.
    server: struct { name: []const u8, otherwise: Otherwise },

    /// What it is when nobody has that name.
    pub const Otherwise = union(enum) { none, current, color: Color };
};

pub const Cap = edges.Cap;
pub const Join = edges.Join;
pub const Rule = enum(u32) { nonzero, evenodd };

/// What lengths in per cent are of.
pub const View = struct {
    width: f32,
    height: f32,
    /// The file gives a value to some name of its own, as in `--main: red`.
    has_names: bool = false,

    pub fn diagonal(view: View) f32 {
        return std.math.hypot(view.width, view.height) / std.math.sqrt2;
    }
};

pub const Style = struct {
    fill: Paint = .{ .color = black },
    fill_rule: Rule = .nonzero,
    fill_opacity: f32 = 1,
    stroke: Paint = .none,
    stroke_opacity: f32 = 1,
    stroke_width: f32 = 1,
    cap: Cap = .butt,
    join: Join = .miter,
    miter: f32 = 4,
    /// As it was written. Empty for a whole line.
    dash: []const u8 = "",
    dash_offset: f32 = 0,
    clip_rule: Rule = .nonzero,
    color: Color = black,
    is_visible: bool = true,
    stroke_is_first: bool = false,
    /// Which ends of a line ask for an arrow, which is not drawn here.
    markers: std.EnumArray(End, bool) = .initFill(false),
    own: Own = .{},

    /// What does not pass to the tags inside.
    pub const Own = struct {
        is_shown: bool = true,
        opacity: f32 = 1,
        clip: ?[]const u8 = null,
        stop_color: Paint = .{ .color = black },
        stop_opacity: f32 = 1,
        /// Where the attribute `transform` says, unless a style says something else.
        moves: enum { as_attribute, none, as_style } = .as_attribute,
        /// Around what it turns. Only the start of the drawing is known here.
        origin: Origin = .unsaid,
        /// Said by a style, and only read from the attributes.
        sizes: Sizes = .empty,
        beyond: Beyond = .{},

        /// Whether it asks for something that is not drawn here.
        pub fn is_beyond(own: *const Own) bool {
            return own.moves == .as_style or own.beyond != Beyond{};
        }
    };

    const Origin = enum { unsaid, start, elsewhere };

    /// How large a shape is and where, which are attributes that a style may say too.
    pub const Size = enum { x, y, width, height, cx, cy, r, rx, ry, d };
    pub const Sizes = std.EnumSet(Size);

    /// Each one by itself, because what a rule says last may take away only one of them.
    const Beyond = packed struct(u6) {
        filter: bool = false,
        mask: bool = false,
        blend: bool = false,
        vector_effect: bool = false,
        /// A shape that is said right there, such as `circle()`.
        clip: bool = false,
        /// A value that has to be worked out from the names of the file.
        variable: bool = false,
    };

    const End = enum { start, mid, end };

    pub fn has_markers(style: *const Style) bool {
        return style.markers.get(.start) or style.markers.get(.mid) or style.markers.get(.end);
    }

    pub fn color_of(style: *const Style, paint: Paint) ?Color {
        return switch (paint) {
            .none => null,
            .current => style.color,
            .color => |color| color,
            .server => |server| switch (server.otherwise) {
                .none => null,
                .current => style.color,
                .color => |color| color,
            },
        };
    }

    /// Of a tag inside of what has the style `outer`: its attributes, then the rules of the sheet,
    /// and then its attribute `style`.
    pub fn of(tag: Tag, outer: *const Style, sheet: *Sheet, view: View) Error!Style {
        var style = outer.*;
        style.own = .{};
        var attributes: text.Attributes = .{ .bytes = tag.attributes };
        while (try attributes.next()) |attribute| {
            const property = names.get(attribute.name) orelse continue;
            // This one is read with the place of the tag.
            if (property == .transform) continue;
            _ = style.set(property, attribute.value, outer, view);
        }
        var said: Said = .{};
        try sheet.apply(tag, &style, outer, view, &said);
        if (tag.get("style")) |value| {
            try style.set_all(value, outer, view, .{ .weight = weight_of_own, .said = &said });
        }
        return style;
    }

    /// Of the attribute `style`: more than any selector. What is important weighs more than all
    /// that is not.
    const weight_of_own = 1 << 62;
    const weight_of_important = 1 << 63;

    /// How much the rule weighs that said each property last.
    const Said = struct {
        weights: [std.enums.values(Property).len]u64 = @splat(0),

        fn weight(said: *Said, property: Property) *u64 {
            return &said.weights[@backingInt(property)];
        }
    };

    /// Declarations separated by semicolons. Each one counts when no heavier rule said the same.
    fn set_all(
        style: *Style,
        value: []const u8,
        outer: *const Style,
        view: View,
        rule: struct { weight: u64, said: *Said },
    ) Error!void {
        var declarations: Declarations = .{ .bytes = value };
        while (try declarations.next()) |declaration| {
            var wanted = try without_comments(declaration.value);
            var weight = rule.weight;
            if (std.mem.indexOfScalar(u8, wanted, '!')) |mark| {
                const word = try without_comments(wanted[mark + 1 ..]);
                // Something else there makes it wrong, and what is wrong is left.
                if (!std.ascii.eqlIgnoreCase(word, "important")) continue;
                wanted = try without_comments(wanted[0..mark]);
                weight |= weight_of_important;
            }
            const property = names.get(declaration.name) orelse {
                if (size_named(declaration.name)) |size| style.own.sizes.insert(size);
                continue;
            };
            if (property == .marker) {
                // The short name says the three, each one where nothing heavier did.
                for ([_]Property{ .@"marker-start", .@"marker-mid", .@"marker-end" }) |end| {
                    const said = rule.said.weight(end);
                    if (said.* <= weight and style.set(end, wanted, outer, view)) said.* = weight;
                }
                continue;
            }
            const heaviest = rule.said.weight(property);
            if (heaviest.* > weight) continue;
            if (style.set(property, wanted, outer, view)) heaviest.* = weight;
        }
    }

    /// Whether something here changes a drawing. The style of a page, such as its animations, does
    /// not.
    fn is_heard(body: []const u8) Error!bool {
        var declarations: Declarations = .{ .bytes = body };
        while (try declarations.next()) |declaration| {
            if (names.has(declaration.name) or size_named(declaration.name) != null) return true;
        }
        return false;
    }

    fn size_named(name: []const u8) ?Size {
        return std.meta.stringToEnum(Size, name);
    }

    const Property = enum {
        fill,
        @"fill-rule",
        @"fill-opacity",
        stroke,
        @"stroke-opacity",
        @"stroke-width",
        @"stroke-linecap",
        @"stroke-linejoin",
        @"stroke-miterlimit",
        @"stroke-dasharray",
        @"stroke-dashoffset",
        @"clip-rule",
        @"clip-path",
        color,
        visibility,
        display,
        opacity,
        @"paint-order",
        @"stop-color",
        @"stop-opacity",
        filter,
        mask,
        @"mix-blend-mode",
        @"vector-effect",
        transform,
        @"transform-origin",
        marker,
        @"marker-start",
        @"marker-mid",
        @"marker-end",
    };

    const names: std.StaticStringMap(Property) = .initComptime(pairs: {
        const all = std.enums.values(Property);
        var pairs: [all.len]struct { []const u8, Property } = undefined;
        for (all, &pairs) |property, *pair| pair.* = .{ @tagName(property), property };
        break :pairs pairs;
    });

    /// What may be said of any property.
    const whole_words: std.StaticStringMapWithEql(
        enum { inherit, initial, unset },
        std.ascii.eqlIgnoreCase,
    ) = .initComptime(.{
        .{ "inherit", .inherit }, .{ "initial", .initial },    .{ "unset", .unset },
        .{ "revert", .unset },    .{ "revert-layer", .unset },
    });

    /// A value that is not understood leaves what there was, as style sheets ask, and then this
    /// is false.
    fn set(
        style: *Style,
        property: Property,
        raw: []const u8,
        outer: *const Style,
        view: View,
    ) bool {
        const value = switch (resolve(text.trim(raw))) {
            .value => |value| value,
            .fallback => |value| {
                style.own.beyond.variable = style.own.beyond.variable or view.has_names;
                // One that is not right is as none.
                const is_right = value.len > 0 and style.set_value(property, value, outer, view);
                return is_right or style.set_value(property, "unset", outer, view);
            },
            .wrong => return false,
            .beyond => {
                style.own.beyond.variable = true;
                return true;
            },
        };
        return style.set_value(property, value, outer, view);
    }

    fn set_value(
        style: *Style,
        property: Property,
        value: []const u8,
        outer: *const Style,
        view: View,
    ) bool {
        if (whole_words.get(value)) |word| {
            // What a tag has before it says anything.
            var fresh = outer.*;
            fresh.own = .{};
            style.inherit(property, switch (word) {
                .inherit => outer,
                .initial => &.{},
                .unset => &fresh,
            });
            if (property == .transform and word != .inherit) style.own.moves = .none;
            return true;
        }
        const is_none = is_word(value, "none");
        switch (property) {
            .fill => return set_paint(&style.fill, value),
            .stroke => return set_paint(&style.stroke, value),
            .@"stop-color" => return set_paint(&style.own.stop_color, value),
            .color => style.color = parse_color(value) orelse return false,
            .@"fill-opacity" => return set_part(&style.fill_opacity, value),
            .@"stroke-opacity" => return set_part(&style.stroke_opacity, value),
            .@"stop-opacity" => return set_part(&style.own.stop_opacity, value),
            .opacity => return set_part(&style.own.opacity, value),
            .@"fill-rule" => return set_word(Rule, &style.fill_rule, value),
            .@"clip-rule" => return set_word(Rule, &style.clip_rule, value),
            .@"stroke-linecap" => return set_word(Cap, &style.cap, value),
            .@"stroke-linejoin" => return set_word(Join, &style.join, value),
            .@"stroke-width" => {
                const width = text.length_of(value, view.diagonal()) orelse return false;
                if (!(width >= 0)) return false;
                style.stroke_width = width;
            },
            .@"stroke-miterlimit" => {
                const limit = text.length_of(value, 1) orelse return false;
                // Below one every corner is cut, as in all the browsers.
                if (!(limit >= 0)) return false;
                style.miter = limit;
            },
            .@"stroke-dasharray" => style.dash = if (is_none) "" else value,
            .@"stroke-dashoffset" => {
                style.dash_offset = text.length_of(value, view.diagonal()) orelse return false;
            },
            .visibility => style.is_visible = is_word(value, "visible"),
            .display => style.own.is_shown = !is_none,
            .@"paint-order" => style.stroke_is_first = is_before(value, "stroke", "fill"),
            .@"clip-path" => style.set_clip(value, is_none),
            .marker => style.markers = .initFill(!is_none),
            .@"marker-start" => style.markers.set(.start, !is_none),
            .@"marker-mid" => style.markers.set(.mid, !is_none),
            .@"marker-end" => style.markers.set(.end, !is_none),
            .filter => style.own.beyond.filter = !is_none,
            .mask => style.own.beyond.mask = !is_none,
            .@"vector-effect" => style.own.beyond.vector_effect = !is_none,
            .@"mix-blend-mode" => style.own.beyond.blend = !is_word(value, "normal"),
            .transform => style.own.moves = if (is_none) .none else .as_style,
            .@"transform-origin" => style.own.origin = origin_of(value) orelse return false,
        }
        return true;
    }

    fn set_clip(style: *Style, value: []const u8, is_none: bool) void {
        const found = if (is_none) null else parse_url(value);
        style.own.clip = if (found) |url| url.name else null;
        style.own.beyond.clip = !is_none and found == null;
    }

    fn inherit(style: *Style, property: Property, outer: *const Style) void {
        switch (property) {
            .fill => style.fill = outer.fill,
            .@"fill-rule" => style.fill_rule = outer.fill_rule,
            .@"fill-opacity" => style.fill_opacity = outer.fill_opacity,
            .stroke => style.stroke = outer.stroke,
            .@"stroke-opacity" => style.stroke_opacity = outer.stroke_opacity,
            .@"stroke-width" => style.stroke_width = outer.stroke_width,
            .@"stroke-linecap" => style.cap = outer.cap,
            .@"stroke-linejoin" => style.join = outer.join,
            .@"stroke-miterlimit" => style.miter = outer.miter,
            .@"stroke-dasharray" => style.dash = outer.dash,
            .@"stroke-dashoffset" => style.dash_offset = outer.dash_offset,
            .@"clip-rule" => style.clip_rule = outer.clip_rule,
            .color => style.color = outer.color,
            .visibility => style.is_visible = outer.is_visible,
            .display => style.own.is_shown = outer.own.is_shown,
            .opacity => style.own.opacity = outer.own.opacity,
            .@"stop-color" => style.own.stop_color = outer.own.stop_color,
            .@"stop-opacity" => style.own.stop_opacity = outer.own.stop_opacity,
            .@"paint-order" => style.stroke_is_first = outer.stroke_is_first,
            .@"clip-path" => {
                style.own.clip = outer.own.clip;
                style.own.beyond.clip = outer.own.beyond.clip;
            },
            .filter => style.own.beyond.filter = outer.own.beyond.filter,
            .mask => style.own.beyond.mask = outer.own.beyond.mask,
            .@"mix-blend-mode" => style.own.beyond.blend = outer.own.beyond.blend,
            .@"vector-effect" => style.own.beyond.vector_effect = outer.own.beyond.vector_effect,
            // The place of the tag around, which is not known here.
            .transform => style.own.moves = .as_style,
            .@"transform-origin" => style.own.origin = outer.own.origin,
            .marker => style.markers = outer.markers,
            .@"marker-start" => style.markers.set(.start, outer.markers.get(.start)),
            .@"marker-mid" => style.markers.set(.mid, outer.markers.get(.mid)),
            .@"marker-end" => style.markers.set(.end, outer.markers.get(.end)),
        }
    }
};

fn set_paint(paint: *Paint, value: []const u8) bool {
    paint.* = parse_paint(value) orelse return false;
    return true;
}

fn set_part(part: *f32, value: []const u8) bool {
    part.* = std.math.clamp(text.length_of(value, 1) orelse return false, 0, 1);
    return true;
}

fn set_word(comptime Word: type, word: *Word, value: []const u8) bool {
    for (std.enums.values(Word)) |known| {
        if (!is_word(value, @tagName(known))) continue;
        word.* = known;
        return true;
    }
    return false;
}

/// The words of a style are the same with small and capital letters, also in an attribute. What
/// the file names by itself is not.
fn is_word(value: []const u8, word: []const u8) bool {
    return std.ascii.eqlIgnoreCase(value, word);
}

fn is_before(value: []const u8, first: []const u8, second: []const u8) bool {
    const a = std.ascii.findIgnoreCase(value, first) orelse return false;
    const b = std.ascii.findIgnoreCase(value, second) orelse return true;
    return a < b;
}

/// Null when some word is of no side. With one side alone the other one is the middle.
fn origin_of(value: []const u8) ?Style.Origin {
    const names = [_][]const u8{ "left", "top", "center", "right", "bottom" };
    var sides = std.mem.tokenizeAny(u8, value, " \t\r\n");
    var count: u32 = 0;
    var is_start = true;
    while (sides.next()) |side| : (count += 1) {
        const name = for (names, 0..) |name, index| {
            if (is_word(side, name)) break index;
        } else null;
        const is_other_word = for (side) |byte| {
            if (!std.ascii.isAlphabetic(byte)) break false;
        } else name == null;
        if (is_other_word) return null;
        const is_zero = if (name) |index| index < 2 else text.length_of(side, 1) == 0;
        if (count < 2 and !is_zero) is_start = false;
    }
    if (count == 0) return null;
    return if (count >= 2 and is_start) .start else .elsewhere;
}

const Resolved = union(enum) {
    value: []const u8,
    /// Of a name that nobody gives a value to. Empty when it says nothing for that.
    fallback: []const u8,
    wrong,
    beyond,
};

/// `var(--name, value)`. A page may give a value to the name, and an image by itself has only the
/// one that comes after the comma, which may be another one of these.
fn resolve(whole: []const u8) Resolved {
    const start = "var(";
    const depth_max = 8;
    var value = whole;
    for (0..depth_max) |depth| {
        const at = std.ascii.findIgnoreCase(value, start) orelse {
            return if (depth == 0) .{ .value = value } else .{ .fallback = value };
        };
        if (at > 0) return .beyond;
        const inside = inside_of(value[start.len..]) orelse return .beyond;
        const comma = std.mem.indexOfScalar(u8, inside, ',') orelse inside.len;
        const name = text.trim(inside[0..comma]);
        if (!std.mem.startsWith(u8, name, "--")) return .wrong;
        for (name) |byte| if (!is_of_name(byte)) return .wrong;
        if (comma == inside.len) return .{ .fallback = "" };
        value = text.trim(inside[comma + 1 ..]);
    }
    return .beyond;
}

/// Up to the parenthesis that ends it, or up to the end when nothing does. Null when something
/// comes after.
fn inside_of(value: []const u8) ?[]const u8 {
    var depth: u32 = 1;
    for (value, 0..) |byte, index| {
        if (byte == '(') depth += 1;
        if (byte != ')') continue;
        depth -= 1;
        if (depth == 0) return if (index + 1 == value.len) value[0..index] else null;
    }
    return value;
}

fn is_of_name(byte: u8) bool {
    return std.ascii.isAlphanumeric(byte) or byte == '-' or byte == '_' or byte >= 0x80;
}

/// Whether a file gives a value to some name, in any of its styles. What only looks like it counts
/// too, and changes nothing where no name is asked for.
pub fn has_names(file: []const u8) bool {
    var at: usize = 0;
    while (std.mem.indexOfPos(u8, file, at, "--")) |start| {
        at = start + 2;
        while (at < file.len and is_of_name(file[at])) at += 1;
        const end = at;
        while (at < file.len and std.ascii.isWhitespace(file[at])) at += 1;
        if (end > start + 2 and at < file.len and file[at] == ':') return true;
    }
    return false;
}

/// The name in `url(#name)`, and what comes after.
fn parse_url(value: []const u8) ?struct { name: []const u8, rest: []const u8 } {
    if (!std.ascii.startsWithIgnoreCase(value, "url(")) return null;
    const end = std.mem.indexOfScalar(u8, value, ')') orelse return null;
    const quoted = text.trim(value["url(".len..end]);
    var inside = std.mem.trim(u8, quoted, "\"'");
    for ([_][]const u8{ "&quot;", "&apos;" }) |quote| {
        if (inside.len < 2 * quote.len or !std.mem.startsWith(u8, inside, quote)) continue;
        if (!std.mem.endsWith(u8, inside, quote)) continue;
        inside = inside[quote.len .. inside.len - quote.len];
    }
    if (inside.len < 2 or inside[0] != '#') return null;
    return .{ .name = inside[1..], .rest = text.trim(value[end + 1 ..]) };
}

fn parse_paint(value: []const u8) ?Paint {
    if (is_word(value, "none")) return .none;
    if (is_word(value, "currentcolor")) return .current;
    if (parse_url(value)) |found| {
        const is_current = is_word(found.rest, "currentcolor");
        const color = parse_color(found.rest);
        return .{ .server = .{
            .name = found.name,
            .otherwise = if (is_current) .current else if (color) |it| .{ .color = it } else .none,
        } };
    }
    return .{ .color = parse_color(value) orelse return null };
}

pub fn parse_color(value: []const u8) ?Color {
    if (value.len == 0) return null;
    if (value[0] == '#') return parse_hexadecimal(value[1..]);
    if (std.mem.indexOfScalar(u8, value, '(') != null) return parse_function(value);
    if (std.ascii.eqlIgnoreCase(value, "transparent")) return .{ 0, 0, 0, 0 };
    const rgb = color_names.get(value) orelse return null;
    return .{ @truncate(rgb >> 16), @truncate(rgb >> 8), @truncate(rgb), 255 };
}

fn parse_hexadecimal(digits: []const u8) ?Color {
    var color: Color = black;
    const is_short = digits.len == 3 or digits.len == 4;
    if (!is_short and digits.len != 6 and digits.len != 8) return null;
    const step: usize = if (is_short) 1 else 2;
    for (color[0 .. digits.len / step], 0..) |*channel, index| {
        const part = digits[index * step ..][0..step];
        for (part) |digit| if (!std.ascii.isHex(digit)) return null;
        const number = std.fmt.parseInt(u8, part, 16) catch return null;
        channel.* = if (is_short) number * 17 else number;
    }
    return color;
}

/// `rgb()`, `hsl()` and `hwb()`, with commas or without them. The last one has none.
fn parse_function(value: []const u8) ?Color {
    var scanner: Scanner = .{ .bytes = value };
    const name = scanner.word();
    if (!scanner.take('(')) return null;
    const is_rgb = std.ascii.eqlIgnoreCase(name, "rgb") or std.ascii.eqlIgnoreCase(name, "rgba");
    const is_hsl = std.ascii.eqlIgnoreCase(name, "hsl") or std.ascii.eqlIgnoreCase(name, "hsla");
    const is_hwb = std.ascii.eqlIgnoreCase(name, "hwb");
    if (!is_rgb and !is_hsl and !is_hwb) return null;
    if (is_hwb and std.mem.indexOfScalar(u8, value, ',') != null) return null;
    var parts: [4]f32 = .{ 0, 0, 0, 1 };
    var count: u32 = 0;
    scanner.skip_space();
    while (!scanner.take(')')) {
        if (count == parts.len) return null;
        const number = scanner.number() orelse return null;
        if (!std.math.isFinite(number)) return null;
        const whole: f32 = if (count == 3) 1 else 255;
        const has_sign = scanner.take('%');
        const is_part = has_sign or (is_hwb and (count == 1 or count == 2));
        parts[count] = if (is_part) number / 100 * whole else number;
        if (!is_rgb and count == 0) {
            if (has_sign) return null;
            parts[0] *= degrees_in(scanner.word()) orelse return null;
            if (!std.math.isFinite(parts[0])) return null;
        }
        count += 1;
        scanner.skip_comma();
        if (scanner.take('/')) scanner.skip_space();
    }
    if (count < 3 or !scanner.is_done()) return null;
    if (is_hsl) parts = from_hue(parts[0], parts[1] / 255, parts[2] / 255, parts[3]);
    if (is_hwb) parts = from_mix(parts[0], parts[1] / 255, parts[2] / 255, parts[3]);
    return .{ byte_of(parts[0]), byte_of(parts[1]), byte_of(parts[2]), byte_of(parts[3] * 255) };
}

/// Of the units of an angle. A number alone is in degrees.
fn degrees_in(unit: []const u8) ?f32 {
    if (unit.len == 0 or std.ascii.eqlIgnoreCase(unit, "deg")) return 1;
    if (std.ascii.eqlIgnoreCase(unit, "turn")) return 360;
    if (std.ascii.eqlIgnoreCase(unit, "grad")) return 0.9;
    if (std.ascii.eqlIgnoreCase(unit, "rad")) return 180.0 / std.math.pi;
    return null;
}

fn byte_of(number: f32) u8 {
    return @intFromFloat(@round(std.math.clamp(number, 0, 255)));
}

fn from_hue(hue: f32, saturation: f32, light: f32, alpha: f32) [4]f32 {
    const s = std.math.clamp(saturation, 0, 1);
    const l = std.math.clamp(light, 0, 1);
    var parts: [4]f32 = .{ 0, 8, 4, alpha };
    for (parts[0..3]) |*part| {
        const k = @mod(part.* + hue / 30, 12);
        const high = @max(-1, @min(k - 3, @min(9 - k, 1)));
        part.* = 255 * (l - s * @min(l, 1 - l) * high);
    }
    return parts;
}

/// A pure color with so much white and so much black. With more than there is room for, a gray.
fn from_mix(hue: f32, white: f32, dark: f32, alpha: f32) [4]f32 {
    const more = @max(0, white);
    const less = @max(0, dark);
    const total = @max(1, more + less);
    var parts = from_hue(hue, 1, 0.5, alpha);
    for (parts[0..3]) |*part| part.* = part.* * (1 - (more + less) / total) + 255 * more / total;
    return parts;
}

/// The style sheets inside of a file. Their selectors are read once and kept by what they ask for,
/// so that a tag only looks at those that may speak of it.
pub const Sheet = struct {
    sheets: [sheets_max][]const u8 = undefined,
    count: u32 = 0,
    /// How much more may be done for all the tags together, in bytes of rules that are read.
    bytes_left: u64 = 32 << 20,
    state: enum { unread, kept, too_many } = .unread,
    selectors: [selectors_max]Selector = undefined,
    selector_count: u16 = 0,
    /// For the hash of what a selector asks for, one more than the last one of its list.
    lists: [lists_count]u16 = @splat(0),

    const sheets_max = 8;
    /// With more, all the rules are read again for each tag.
    const selectors_max = 1_024;
    const lists_count = 256;
    /// Looking at a selector and at what it says takes as long as reading this many bytes.
    const bytes_per_selector = 64;
    /// What a rule says is read again for each tag that it speaks of, and each byte of it takes as
    /// long as passing over this many.
    const bytes_per_said = 16;

    const Selector = struct {
        text: []const u8,
        body: []const u8,
        /// Of one thing that the tag needs to have.
        hash: u32,
        /// Of its rule. Of two that weigh the same, the last one wins.
        order: u32,
        /// One more than the next one of the list. Zero at the end.
        next: u16,
    };

    /// `tag` was just read, and it is a `style`.
    pub fn add(sheet: *Sheet, tags: *const text.Tags, tag: Tag) Error!void {
        if (tag.is_empty) return;
        if (sheet.count == sheets_max) return error.TooLarge;
        sheet.sheets[sheet.count] = tags.bytes[tag.end..tags.at];
        sheet.count += 1;
    }

    /// The rules that speak of this tag. The last one of those that weigh the most says each
    /// property.
    fn apply(
        sheet: *Sheet,
        tag: Tag,
        style: *Style,
        outer: *const Style,
        view: View,
        said: *Style.Said,
    ) Error!void {
        if (sheet.count == 0) return;
        if (sheet.state == .unread) try sheet.read();
        const named: Named = .{
            .name = tag.name,
            .id = tag.get("id"),
            .classes = tag.get("class") orelse "",
        };
        var target: Target = .{
            .named = &named,
            .style = style,
            .outer = outer,
            .view = view,
            .said = said,
        };
        if (sheet.state == .too_many) return sheet.apply_all(&target);
        try sheet.apply_list(hash_of(.any, ""), &target);
        try sheet.apply_list(hash_of(.name, named.name), &target);
        if (named.id) |id| try sheet.apply_list(hash_of(.id, id), &target);
        var classes = std.mem.tokenizeAny(u8, named.classes, " \t\r\n");
        while (classes.next()) |class| try sheet.apply_list(hash_of(.class, class), &target);
    }

    const Target = struct {
        named: *const Named,
        style: *Style,
        outer: *const Style,
        view: View,
        said: *Style.Said,

        fn set(target: *Target, weight: u32, order: u32, body: []const u8) Error!void {
            try target.style.set_all(body, target.outer, target.view, .{
                .weight = @as(u64, weight) << 32 | order,
                .said = target.said,
            });
        }
    };

    fn spend(sheet: *Sheet, bytes: u64) Error!void {
        if (bytes > sheet.bytes_left) return error.TooLarge;
        sheet.bytes_left -= bytes;
    }

    /// Each class that a selector names is looked for in all the ones of the tag, letter by letter.
    fn times_of(named: *const Named) u64 {
        return 1 + named.classes.len / 8;
    }

    fn apply_list(sheet: *Sheet, hash: u32, target: *Target) Error!void {
        var next = sheet.lists[hash % lists_count];
        while (next != 0) {
            const selector = &sheet.selectors[next - 1];
            next = selector.next;
            try sheet.spend(1);
            if (selector.hash != hash) continue;
            const cost = selector.text.len * times_of(target.named) +
                selector.body.len * bytes_per_said;
            try sheet.spend(bytes_per_selector + cost);
            const weight = try weight_of_one(selector.text, target.named) orelse continue;
            try target.set(weight, selector.order, selector.body);
        }
    }

    fn apply_all(sheet: *Sheet, target: *Target) Error!void {
        var order: u32 = 1;
        for (sheet.sheets[0..sheet.count]) |bytes| {
            try sheet.spend(bytes.len * times_of(target.named));
            var rules: Rules = .{ .bytes = bytes };
            while (try rules.next()) |rule| : (order += 1) {
                const found = weight_of(rule.selectors, target.named) catch |failure|
                    try leave_out(failure, rule.body);
                const weight = found orelse continue;
                try sheet.spend(rule.body.len * bytes_per_said);
                try target.set(weight, order, rule.body);
            }
        }
    }

    fn read(sheet: *Sheet) Error!void {
        var order: u32 = 1;
        for (sheet.sheets[0..sheet.count]) |bytes| {
            try sheet.spend(bytes.len);
            var rules: Rules = .{ .bytes = bytes };
            while (try rules.next()) |rule| : (order += 1) {
                var each = std.mem.splitScalar(u8, rule.selectors, ',');
                while (each.next()) |raw| {
                    const selector = text.trim(raw);
                    const found = hash_of_selector(selector) catch |failure|
                        try leave_out(failure, rule.body);
                    const hash = found orelse continue;
                    if (sheet.selector_count == selectors_max) {
                        sheet.state = .too_many;
                        return;
                    }
                    const list = &sheet.lists[hash % lists_count];
                    sheet.selectors[sheet.selector_count] = .{
                        .text = selector,
                        .body = rule.body,
                        .hash = hash,
                        .order = order,
                        .next = list.*,
                    };
                    sheet.selector_count += 1;
                    list.* = sheet.selector_count;
                }
            }
        }
        sheet.state = .kept;
    }
};

/// A selector that is not understood matters only when its rule changes the drawing.
fn leave_out(failure: Error, body: []const u8) Error!?u32 {
    if (failure != error.Unsupported or try Style.is_heard(body)) return failure;
    return null;
}

const Asked = enum(u8) { any, name, class, id };

fn hash_of(asked: Asked, name: []const u8) u32 {
    var hash: std.hash.Fnv1a_32 = .init();
    hash.update(&.{@backingInt(asked)});
    hash.update(name);
    return hash.final();
}

/// Of what few tags have: its identifier, or else its first class, or else its name. Null when it
/// speaks of no tag.
fn hash_of_selector(selector: []const u8) Error!?u32 {
    if (!try may_match(selector)) return null;
    const start = std.mem.indexOfAny(u8, selector, ".#:") orelse selector.len;
    const id = std.mem.indexOfScalar(u8, selector, '#');
    if (id orelse std.mem.indexOfScalar(u8, selector, '.')) |at| {
        const end = std.mem.indexOfAnyPos(u8, selector, at + 1, ".#:") orelse selector.len;
        return hash_of(if (id == null) .class else .id, selector[at + 1 .. end]);
    }
    const name = selector[0..start];
    const is_any = name.len == 0 or std.mem.eql(u8, name, "*");
    return if (is_any) hash_of(.any, "") else hash_of(.name, name);
}

/// Whether a tag of a picture can be so. The names that are not here depend on other tags.
const states: std.StaticStringMapWithEql(bool, std.ascii.eqlIgnoreCase) = .initComptime(.{
    .{ "root", true },
    .{ "hover", false },
    .{ "active", false },
    .{ "focus", false },
    .{ "focus-visible", false },
    .{ "focus-within", false },
    .{ "visited", false },
});

/// What asks for the tags around it is refused: leaving it out would draw something else.
fn may_match(selector: []const u8) Error!bool {
    if (selector.len == 0) return error.Damaged;
    // Whoever writes XML again makes `&gt;` of a `>`.
    if (std.mem.indexOfAny(u8, selector, " \t\r\n>+~[/&") != null) return error.Unsupported;
    var may = true;
    var rest = selector;
    while (std.mem.indexOfScalar(u8, rest, ':')) |colon| {
        rest = rest[colon + 1 ..];
        // Such as `::before`: a part that no tag of a picture has.
        if (std.mem.startsWith(u8, rest, ":")) return false;
        const end = std.mem.indexOfAny(u8, rest, ".#:") orelse rest.len;
        if (!(states.get(rest[0..end]) orelse return error.Unsupported)) may = false;
    }
    return may;
}

/// Where `mark` is for the first time from `start` on, not counting comments, or else the end.
fn end_of(bytes: []const u8, start: usize, mark: u8) Error!usize {
    var at = start;
    while (std.mem.indexOfAnyPos(u8, bytes, at, &.{ mark, '/' })) |found| {
        if (bytes[found] == mark) return found;
        at = found + 1;
        if (!std.mem.startsWith(u8, bytes[found..], "/*")) continue;
        at = (std.mem.indexOfPos(u8, bytes, found + 2, "*/") orelse return error.Damaged) + 2;
    }
    return bytes.len;
}

/// What is between the semicolons, comments aside.
const Declarations = struct {
    bytes: []const u8,
    at: u32 = 0,

    const Found = struct { name: []const u8, value: []const u8 };

    fn next(declarations: *Declarations) Error!?Found {
        const bytes = declarations.bytes;
        while (declarations.at < bytes.len) {
            var end = try end_of(bytes, declarations.at, ';');
            // A browser writes the quotes of a value so, and this one belongs to them.
            while (end < bytes.len and text.ends_word(bytes[declarations.at..end])) {
                end = try end_of(bytes, end + 1, ';');
            }
            const one = bytes[declarations.at..end];
            declarations.at = @intCast(end + 1);
            const colon = try end_of(one, 0, ':');
            if (colon == one.len) continue;
            return .{ .name = try without_comments(one[0..colon]), .value = one[colon + 1 ..] };
        }
        return null;
    }
};

/// Without the spaces and comments around it. One in the middle is refused, because nothing here
/// is copied.
fn without_comments(piece: []const u8) Error![]const u8 {
    var rest = text.trim(piece);
    while (std.mem.startsWith(u8, rest, "/*")) {
        const end = std.mem.indexOfPos(u8, rest, 2, "*/") orelse return error.Damaged;
        rest = text.trim(rest[end + 2 ..]);
    }
    while (std.mem.endsWith(u8, rest, "*/")) {
        const start = std.mem.lastIndexOf(u8, rest, "/*") orelse return error.Damaged;
        rest = text.trim(rest[0..start]);
    }
    if (std.mem.indexOf(u8, rest, "/*") != null) return error.Unsupported;
    return rest;
}

/// What a selector may ask of a tag.
const Named = struct { name: []const u8, id: ?[]const u8, classes: []const u8 };

const Rules = struct {
    bytes: []const u8,
    at: u32 = 0,
    /// What is between those marks is not XML.
    is_in_data: bool = false,
    /// How many bytes were looked at to find where each rule ends. Only the tests ask for it.
    looked: u64 = 0,

    const Found = struct { selectors: []const u8, body: []const u8 };

    fn next(rules: *Rules) Error!?Found {
        while (try rules.skip()) {
            const rest = rules.bytes[rules.at..];
            const open = try end_of(rest, 0, '{');
            rules.looked += open;
            if (rest[0] == '@') {
                // Only before its block. A sheet may have thousands of these and no semicolon.
                const end = try end_of(rest[0..open], 0, ';');
                rules.looked += end;
                if (end < open) {
                    rules.at += @intCast(end + 1);
                    continue;
                }
                if (open == rest.len) return rules.leave();
                // What is said for some screens or for letters changes nothing here.
                try rules.skip_block(rules.at + open);
                continue;
            }
            // A style sheet that is cut short ends there: what is open is closed.
            if (open == rest.len) return rules.leave();
            const end = try end_of(rest, open, '}');
            rules.at += @intCast(@min(end + 1, rest.len));
            return .{ .selectors = rest[0..open], .body = rest[open + 1 .. end] };
        }
        return null;
    }

    fn leave(rules: *Rules) ?Found {
        rules.at = @intCast(rules.bytes.len);
        return null;
    }

    /// Spaces and comments, of both kinds. False at the end.
    fn skip(rules: *Rules) Error!bool {
        scan: while (rules.at < rules.bytes.len) {
            const rest = rules.bytes[rules.at..];
            if (text.is_space(rest[0])) {
                rules.at += 1;
                continue;
            }
            if (!rules.is_in_data and std.mem.startsWith(u8, rest, "<!--")) {
                const end = std.mem.indexOf(u8, rest, "-->") orelse return error.Damaged;
                rules.at += @intCast(end + "-->".len);
                continue;
            }
            for ([_][]const u8{ "<![CDATA[", "]]>", "<!--", "-->" }, 0..) |mark, index| {
                if (!std.mem.startsWith(u8, rest, mark)) continue;
                if (index < 2) rules.is_in_data = index == 0;
                rules.at += @intCast(mark.len);
                continue :scan;
            }
            if (!std.mem.startsWith(u8, rest, "/*")) return true;
            const end = std.mem.indexOfPos(u8, rest, 2, "*/") orelse return error.Damaged;
            rules.at += @intCast(end + 2);
        }
        return false;
    }

    fn skip_block(rules: *Rules, open: usize) Error!void {
        var depth: u32 = 0;
        var at = open;
        while (at < rules.bytes.len) : (at += 1) {
            if (std.mem.startsWith(u8, rules.bytes[at..], "/*")) {
                const end = std.mem.indexOfPos(u8, rules.bytes, at + 2, "*/");
                at = (end orelse return error.Damaged) + 1;
                continue;
            }
            if (rules.bytes[at] == '{') depth += 1;
            if (rules.bytes[at] == '}') depth -= 1;
            if (depth > 0) continue;
            rules.at = @intCast(at + 1);
            return;
        }
        rules.at = @intCast(rules.bytes.len);
    }
};

/// Of the heaviest selector of a list that speaks of the tag. Null when none does.
fn weight_of(selectors: []const u8, tag: *const Named) Error!?u32 {
    var heaviest: ?u32 = null;
    var each = std.mem.splitScalar(u8, selectors, ',');
    while (each.next()) |raw| {
        const weight = try weight_of_one(text.trim(raw), tag) orelse continue;
        heaviest = @max(heaviest orelse 0, weight);
    }
    return heaviest;
}

/// A name, classes and an identifier, all of the same tag.
fn weight_of_one(selector: []const u8, tag: *const Named) Error!?u32 {
    if (!try may_match(selector)) return null;
    // Apart, so that no number of the ones that weigh less is worth one that weighs more.
    var names: u32 = 0;
    var classes: u32 = 0;
    var ids: u32 = 0;
    var at: usize = std.mem.indexOfAny(u8, selector, ".#:") orelse selector.len;
    const name = selector[0..at];
    if (name.len > 0 and !std.mem.eql(u8, name, "*")) {
        if (!std.mem.eql(u8, name, tag.name)) return null;
        names = 1;
    }
    while (at < selector.len) {
        const end = std.mem.indexOfAnyPos(u8, selector, at + 1, ".#:") orelse selector.len;
        const wanted = selector[at + 1 .. end];
        if (selector[at] == ':') {
            // Only `:root` comes this far, and an `svg` inside of another is not drawn here.
            if (!std.mem.eql(u8, tag.name, "svg")) return null;
            classes = @min(classes + 1, same_max);
        } else if (selector[at] == '#') {
            if (!std.mem.eql(u8, tag.id orelse return null, wanted)) return null;
            ids = @min(ids + 1, same_max);
        } else {
            if (!has_class(tag.classes, wanted)) return null;
            classes = @min(classes + 1, same_max);
        }
        at = end;
    }
    return ids << 20 | classes << 10 | names;
}

/// The same class or identifier many times weighs no more than this many.
const same_max = 1_023;

fn has_class(classes: []const u8, wanted: []const u8) bool {
    var each = std.mem.tokenizeAny(u8, classes, " \t\r\n");
    while (each.next()) |class| if (std.mem.eql(u8, class, wanted)) return true;
    return false;
}

const color_names: std.StaticStringMapWithEql(u24, std.ascii.eqlIgnoreCase) = .initComptime(.{
    .{ "aliceblue", 0xf0f8ff },
    .{ "antiquewhite", 0xfaebd7 },
    .{ "aqua", 0x00ffff },
    .{ "aquamarine", 0x7fffd4 },
    .{ "azure", 0xf0ffff },
    .{ "beige", 0xf5f5dc },
    .{ "bisque", 0xffe4c4 },
    .{ "black", 0x000000 },
    .{ "blanchedalmond", 0xffebcd },
    .{ "blue", 0x0000ff },
    .{ "blueviolet", 0x8a2be2 },
    .{ "brown", 0xa52a2a },
    .{ "burlywood", 0xdeb887 },
    .{ "cadetblue", 0x5f9ea0 },
    .{ "chartreuse", 0x7fff00 },
    .{ "chocolate", 0xd2691e },
    .{ "coral", 0xff7f50 },
    .{ "cornflowerblue", 0x6495ed },
    .{ "cornsilk", 0xfff8dc },
    .{ "crimson", 0xdc143c },
    .{ "cyan", 0x00ffff },
    .{ "darkblue", 0x00008b },
    .{ "darkcyan", 0x008b8b },
    .{ "darkgoldenrod", 0xb8860b },
    .{ "darkgray", 0xa9a9a9 },
    .{ "darkgreen", 0x006400 },
    .{ "darkgrey", 0xa9a9a9 },
    .{ "darkkhaki", 0xbdb76b },
    .{ "darkmagenta", 0x8b008b },
    .{ "darkolivegreen", 0x556b2f },
    .{ "darkorange", 0xff8c00 },
    .{ "darkorchid", 0x9932cc },
    .{ "darkred", 0x8b0000 },
    .{ "darksalmon", 0xe9967a },
    .{ "darkseagreen", 0x8fbc8f },
    .{ "darkslateblue", 0x483d8b },
    .{ "darkslategray", 0x2f4f4f },
    .{ "darkslategrey", 0x2f4f4f },
    .{ "darkturquoise", 0x00ced1 },
    .{ "darkviolet", 0x9400d3 },
    .{ "deeppink", 0xff1493 },
    .{ "deepskyblue", 0x00bfff },
    .{ "dimgray", 0x696969 },
    .{ "dimgrey", 0x696969 },
    .{ "dodgerblue", 0x1e90ff },
    .{ "firebrick", 0xb22222 },
    .{ "floralwhite", 0xfffaf0 },
    .{ "forestgreen", 0x228b22 },
    .{ "fuchsia", 0xff00ff },
    .{ "gainsboro", 0xdcdcdc },
    .{ "ghostwhite", 0xf8f8ff },
    .{ "gold", 0xffd700 },
    .{ "goldenrod", 0xdaa520 },
    .{ "gray", 0x808080 },
    .{ "green", 0x008000 },
    .{ "greenyellow", 0xadff2f },
    .{ "grey", 0x808080 },
    .{ "honeydew", 0xf0fff0 },
    .{ "hotpink", 0xff69b4 },
    .{ "indianred", 0xcd5c5c },
    .{ "indigo", 0x4b0082 },
    .{ "ivory", 0xfffff0 },
    .{ "khaki", 0xf0e68c },
    .{ "lavender", 0xe6e6fa },
    .{ "lavenderblush", 0xfff0f5 },
    .{ "lawngreen", 0x7cfc00 },
    .{ "lemonchiffon", 0xfffacd },
    .{ "lightblue", 0xadd8e6 },
    .{ "lightcoral", 0xf08080 },
    .{ "lightcyan", 0xe0ffff },
    .{ "lightgoldenrodyellow", 0xfafad2 },
    .{ "lightgray", 0xd3d3d3 },
    .{ "lightgreen", 0x90ee90 },
    .{ "lightgrey", 0xd3d3d3 },
    .{ "lightpink", 0xffb6c1 },
    .{ "lightsalmon", 0xffa07a },
    .{ "lightseagreen", 0x20b2aa },
    .{ "lightskyblue", 0x87cefa },
    .{ "lightslategray", 0x778899 },
    .{ "lightslategrey", 0x778899 },
    .{ "lightsteelblue", 0xb0c4de },
    .{ "lightyellow", 0xffffe0 },
    .{ "lime", 0x00ff00 },
    .{ "limegreen", 0x32cd32 },
    .{ "linen", 0xfaf0e6 },
    .{ "magenta", 0xff00ff },
    .{ "maroon", 0x800000 },
    .{ "mediumaquamarine", 0x66cdaa },
    .{ "mediumblue", 0x0000cd },
    .{ "mediumorchid", 0xba55d3 },
    .{ "mediumpurple", 0x9370db },
    .{ "mediumseagreen", 0x3cb371 },
    .{ "mediumslateblue", 0x7b68ee },
    .{ "mediumspringgreen", 0x00fa9a },
    .{ "mediumturquoise", 0x48d1cc },
    .{ "mediumvioletred", 0xc71585 },
    .{ "midnightblue", 0x191970 },
    .{ "mintcream", 0xf5fffa },
    .{ "mistyrose", 0xffe4e1 },
    .{ "moccasin", 0xffe4b5 },
    .{ "navajowhite", 0xffdead },
    .{ "navy", 0x000080 },
    .{ "oldlace", 0xfdf5e6 },
    .{ "olive", 0x808000 },
    .{ "olivedrab", 0x6b8e23 },
    .{ "orange", 0xffa500 },
    .{ "orangered", 0xff4500 },
    .{ "orchid", 0xda70d6 },
    .{ "palegoldenrod", 0xeee8aa },
    .{ "palegreen", 0x98fb98 },
    .{ "paleturquoise", 0xafeeee },
    .{ "palevioletred", 0xdb7093 },
    .{ "papayawhip", 0xffefd5 },
    .{ "peachpuff", 0xffdab9 },
    .{ "peru", 0xcd853f },
    .{ "pink", 0xffc0cb },
    .{ "plum", 0xdda0dd },
    .{ "powderblue", 0xb0e0e6 },
    .{ "purple", 0x800080 },
    .{ "rebeccapurple", 0x663399 },
    .{ "red", 0xff0000 },
    .{ "rosybrown", 0xbc8f8f },
    .{ "royalblue", 0x4169e1 },
    .{ "saddlebrown", 0x8b4513 },
    .{ "salmon", 0xfa8072 },
    .{ "sandybrown", 0xf4a460 },
    .{ "seagreen", 0x2e8b57 },
    .{ "seashell", 0xfff5ee },
    .{ "sienna", 0xa0522d },
    .{ "silver", 0xc0c0c0 },
    .{ "skyblue", 0x87ceeb },
    .{ "slateblue", 0x6a5acd },
    .{ "slategray", 0x708090 },
    .{ "slategrey", 0x708090 },
    .{ "snow", 0xfffafa },
    .{ "springgreen", 0x00ff7f },
    .{ "steelblue", 0x4682b4 },
    .{ "tan", 0xd2b48c },
    .{ "teal", 0x008080 },
    .{ "thistle", 0xd8bfd8 },
    .{ "tomato", 0xff6347 },
    .{ "turquoise", 0x40e0d0 },
    .{ "violet", 0xee82ee },
    .{ "wheat", 0xf5deb3 },
    .{ "white", 0xffffff },
    .{ "whitesmoke", 0xf5f5f5 },
    .{ "yellow", 0xffff00 },
    .{ "yellowgreen", 0x9acd32 },
});

test "svg_style: a color is said in many ways" {
    const cases = [_]struct { []const u8, Color }{
        .{ "#f80", .{ 255, 136, 0, 255 } },
        .{ "#f808", .{ 255, 136, 0, 136 } },
        .{ "#FF8800", .{ 255, 136, 0, 255 } },
        .{ "#ff880080", .{ 255, 136, 0, 128 } },
        .{ "rgb(255, 136,0)", .{ 255, 136, 0, 255 } },
        .{ "rgba(100%,50%,0%,.5)", .{ 255, 128, 0, 128 } },
        .{ "rgb(1 2 3 / 50%)", .{ 1, 2, 3, 128 } },
        .{ "rgb(300,-5,0)", .{ 255, 0, 0, 255 } },
        .{ "hsl(120, 100%, 25%)", .{ 0, 128, 0, 255 } },
        .{ "hsl(0deg 0% 50%)", .{ 128, 128, 128, 255 } },
        .{ "hwb(120 20% 30%)", .{ 51, 179, 51, 255 } },
        .{ "hwb(.5turn 0 50 / 50%)", .{ 0, 128, 128, 128 } },
        .{ "HWB(60 80% 80%)", .{ 128, 128, 128, 255 } },
        .{ "Tomato", .{ 255, 99, 71, 255 } },
        .{ "transparent", .{ 0, 0, 0, 0 } },
    };
    for (cases) |case| try std.testing.expectEqual(case[1], parse_color(case[0]).?);
    const wrong = [_][]const u8{
        "",               "#", "#ff", "#fffff", "#ggg", "#+12", "rgb(1,2)", "rgb(1,2,3", "nothing",
        "hwb(0, 0%, 0%)",
    };
    for (wrong) |value|
        try std.testing.expectEqual(null, parse_color(value));
}

fn test_style(sheet: []const u8, tag: []const u8) Error!Style {
    var tags: text.Tags = .{ .bytes = tag };
    var all: Sheet = .{ .count = 1 };
    all.sheets[0] = sheet;
    const outer: Style = .{ .stroke_width = 7, .own = .{ .opacity = 0.5 } };
    const open = (try tags.next()).?.open;
    return .of(open, &outer, &all, .{ .width = 30, .height = 40 });
}

test "svg_style: what weighs more wins, and what is not said comes from outside" {
    const sheet =
        \\<![CDATA[ /* first */ @media print { .a { fill: blue } } @import "x";
        \\ path { fill: red; stroke: red } .a, #b { fill: lime } .c.a{fill:#010203}
        \\ .a:hover { fill: white } .a { stroke: blue } ]]>
    ;
    const plain = try test_style(sheet, "<path fill='white' stroke-linecap='round'/>");
    try std.testing.expectEqual(Color{ 255, 0, 0, 255 }, plain.fill.color);
    try std.testing.expectEqual(.round, plain.cap);
    try std.testing.expectEqual(7, plain.stroke_width);
    try std.testing.expectEqual(1, plain.own.opacity);
    const class = try test_style(sheet, "<path class='z a'/>");
    try std.testing.expectEqual(Color{ 0, 255, 0, 255 }, class.fill.color);
    try std.testing.expectEqual(Color{ 0, 0, 255, 255 }, class.stroke.color);
    const two = try test_style(sheet, "<path class='a c' style='stroke:none;opacity:50%'/>");
    try std.testing.expectEqual(Color{ 1, 2, 3, 255 }, two.fill.color);
    try std.testing.expectEqual(.none, two.stroke);
    try std.testing.expectEqual(0.5, two.own.opacity);
    const named = try test_style(sheet, "<path id='b' class='a c' opacity='inherit'/>");
    try std.testing.expectEqual(Color{ 0, 255, 0, 255 }, named.fill.color);
    try std.testing.expectEqual(0.5, named.own.opacity);
}

test "svg_style: of two rules that weigh the same, the last one wins" {
    const sheet = ".a{fill:red;stroke:lime}.b{fill:lime;fill:blue}" ++
        "path{fill:lime}path{stroke:red}.a{opacity:.5}";
    const style = try test_style(sheet, "<path class='b a'/>");
    try std.testing.expectEqual(Color{ 0, 0, 255, 255 }, style.fill.color);
    try std.testing.expectEqual(Color{ 0, 255, 0, 255 }, style.stroke.color);
    try std.testing.expectEqual(0.5, style.own.opacity);
}

const TestText = struct {
    room: [9 << 10]u8 = undefined,
    used: u32 = 0,

    fn add(all: *TestText, piece: []const u8, times: u32) void {
        for (0..times) |_| {
            @memcpy(all.room[all.used..][0..piece.len], piece);
            all.used += @intCast(piece.len);
        }
    }
};

test "svg_style: an identifier weighs more than any number of classes, however many there are" {
    const tag = "<path id='b' class='a'/>";
    var sheet: TestText = .{};
    sheet.add(".a", 1_024);
    sheet.add("{fill:red;stroke:red}#b{fill:lime}", 1);
    sheet.add(".a", 1_024);
    sheet.add("{fill:blue}", 1);
    const style = try test_style(sheet.room[0..sheet.used], tag);
    try std.testing.expectEqual(Color{ 0, 255, 0, 255 }, style.fill.color);
    try std.testing.expectEqual(Color{ 255, 0, 0, 255 }, style.stroke.color);
    sheet.used = 0;
    sheet.add("#b", 4_096);
    sheet.add("{fill:red}", 1);
    const many = try test_style(sheet.room[0..sheet.used], tag);
    try std.testing.expectEqual(Color{ 255, 0, 0, 255 }, many.fill.color);
    // What is not understood leaves what a lighter rule said, also when that one comes later.
    const wrong = try test_style("#b{fill:nothing}.a{fill:lime}", tag);
    try std.testing.expectEqual(Color{ 0, 255, 0, 255 }, wrong.fill.color);
}

test "svg_style: what is not drawn here is told, and what is not understood is left" {
    const tag = "<g fill='url(#a) red' clip-path=\"url('#b')\" stroke='#12' stroke-width='10%'/>";
    const style = try test_style("", tag);
    try std.testing.expectEqualStrings("a", style.fill.server.name);
    try std.testing.expectEqual(Color{ 255, 0, 0, 255 }, style.fill.server.otherwise.color);
    try std.testing.expectEqualStrings("b", style.own.clip.?);
    try std.testing.expectEqual(.none, style.stroke);
    try std.testing.expectApproxEqAbs(3.5355, style.stroke_width, 1e-4);
    try std.testing.expect(!style.own.is_beyond());
    for ([_][]const u8{
        "<g filter='url(#a)'/>",           "<g mask='url(#a)'/>", "<g clip-path='circle(1)'/>",
        "<g style='transform:scale(2)'/>",
    }) |other| try std.testing.expect((try test_style("", other)).own.is_beyond());
    try std.testing.expectError(error.Unsupported, test_style("g > g{fill:red}", "<g/>"));
    for ([_][]const u8{ "/*", "{}" }) |sheet|
        try std.testing.expectError(error.Damaged, test_style(sheet, "<g/>"));
}

test "svg_style: a sheet that is cut short says what it had said" {
    const red: Color = .{ 255, 0, 0, 255 };
    for ([_][]const u8{
        "g{fill:red",        "g{fill:red}g",                     "g{fill:red}g{",
        "g{fill:red}@page",  "g{fill:red}@page x",               "g{fill:red;stroke:",
        "g{fill:red}@page{", "g{fill:red}@media x{g{fill:lime}",
    }) |sheet| {
        errdefer std.debug.print("{s}\n", .{sheet});
        try std.testing.expectEqual(red, (try test_style(sheet, "<g/>")).fill.color);
    }
}

test "svg_style: a comment of XML hides what is inside, and those of data do not" {
    const red: Color = .{ 255, 0, 0, 255 };
    for ([_][]const u8{
        "<!-- g{fill:lime} -->g{fill:red}",
        "g{fill:red}<!--g{fill:lime}-->",
        "<![CDATA[<!-- g{fill:red} -->]]>",
        "<![CDATA[g{fill:lime}]]><!-- g{fill:lime} --> g{fill:red}",
    }) |sheet| {
        errdefer std.debug.print("{s}\n", .{sheet});
        try std.testing.expectEqual(red, (try test_style(sheet, "<g/>")).fill.color);
    }
}

test "svg_style: any property may go back to where it started" {
    var sheet: Sheet = .{};
    const outer: Style = .{ .fill = .none, .stroke_width = 7, .own = .{ .opacity = 0.5 } };
    const file = "<g fill='INITIAL' stroke-width='unset' opacity='initial' style='opacity:unset'/>";
    var tags: text.Tags = .{ .bytes = file };
    const tag = (try tags.next()).?.open;
    const style: Style = try .of(tag, &outer, &sheet, .{ .width = 1, .height = 1 });
    try std.testing.expectEqual(black, style.fill.color);
    try std.testing.expectEqual(7, style.stroke_width);
    try std.testing.expectEqual(1, style.own.opacity);
}

test "svg_style: only a transform that goes back to its start moves nothing" {
    var sheet: Sheet = .{};
    const Case = struct { file: []const u8, is_moved: bool };
    for ([_]Case{
        .{ .file = "<g transform='scale(2)' fill='initial'/>", .is_moved = true },
        .{ .file = "<g transform='scale(2)' style='fill:unset'/>", .is_moved = true },
        .{ .file = "<g transform='scale(2)' style='transform:initial'/>", .is_moved = false },
        .{ .file = "<g transform='scale(2)' style='transform:unset'/>", .is_moved = false },
    }) |case| {
        var tags: text.Tags = .{ .bytes = case.file };
        const tag = (try tags.next()).?.open;
        const style: Style = try .of(tag, &.{}, &sheet, .{ .width = 1, .height = 1 });
        try std.testing.expectEqual(case.is_moved, style.own.moves != .none);
    }
}

test "svg_style: with more selectors than are kept, a tag gets the same" {
    const Text = struct { room: [16_384]u8 = undefined, used: u32 = 0 };
    const rules = "*{fill:red;stroke:red}path{fill:blue}.a,.b{fill:lime;opacity:.5}" ++
        "path.b{stroke:blue}#c.a{opacity:.25}g{fill:none}.a:hover{fill:none}";
    var many: Text = .{};
    for (0..1_100) |index| {
        const rule = try std.fmt.bufPrint(many.room[many.used..], ".x{d}{{}}", .{index});
        many.used += @intCast(rule.len);
    }
    @memcpy(many.room[many.used..][0..rules.len], rules);
    many.used += rules.len;
    for ([_][]const u8{
        "<path/>",
        "<g/>",
        "<path class='a'/>",
        "<g class=' b\ta '/>",
        "<path id='c'/>",
        "<rect id='c' class='a b'/>",
        "<path class='x7 b'/>",
        "<rect class='aa'/>",
    }) |tag| {
        const few = try test_style(rules, tag);
        const all = try test_style(many.room[0..many.used], tag);
        try std.testing.expectEqualDeep(few, all);
    }
}

/// How many bytes `Rules` looks at to go through all of a sheet.
fn looked_at(sheet: []const u8) Error!u64 {
    var rules: Rules = .{ .bytes = sheet };
    while (try rules.next()) |_| {}
    return rules.looked;
}

test "svg_style: a rule with an @ is passed over without looking at all that follows" {
    const each = "@a{b{}}";
    const sheets: [1_000][each.len]u8 = @splat(each.*);
    const some = try looked_at(@ptrCast(sheets[0..10]));
    try std.testing.expect(some > 0);
    try std.testing.expectEqual(100 * some, try looked_at(@ptrCast(&sheets)));
    // One without a block ends where it says, whatever comes after it.
    for ([_]struct { []const u8, ?[]const u8 }{
        .{ "@a;b{c}", "b" },       .{ "@a b;c{d}", "c" },
        .{ "@a{;}b{c}", "b" },     .{ "@a/*{;*/{}b{c}", "b" },
        .{ "@a/*;{*/;b{c}", "b" }, .{ "@a{}", null },
        .{ "@a;", null },
    }) |case| {
        var rules: Rules = .{ .bytes = case[0] };
        const found = try rules.next();
        if (case[1]) |selectors| {
            try std.testing.expectEqualStrings(selectors, found.?.selectors);
        } else try std.testing.expect(found == null);
    }
    for ([_][]const u8{ "@a", "@a b", "@a/*;*/", "@a{" }) |cut| {
        var rules: Rules = .{ .bytes = cut };
        try std.testing.expectEqual(null, try rules.next());
    }
}

test "svg_style: comments, what is important, and the states of a tag" {
    const red: Color = .{ 255, 0, 0, 255 };
    const tag = "<rect class='a' id='i'/>";
    for ([_][2][]const u8{
        .{ ".a{/* a; } comment: */ fill:red}", tag },
        .{ ".a{fill:/* a comment */red /* and; another */}", tag },
        .{ ".a{fill/**/:red}", tag },
        .{ "@media print{/* } */.a{fill:lime}}.a{fill:red}", tag },
        .{ "", "<rect style='/* a; comment */fill:red'/>" },
        .{ ".a{fill:red!important}#i{fill:lime}", tag },
        .{ ".a{fill:red ! IMPORTANT;fill:lime}", tag },
        .{ ".a{fill:red!important}", "<rect class='a' style='fill:lime'/>" },
        .{ "#i{fill:lime!important}", "<rect id='i' style='fill:red!important'/>" },
        // What is wrong is left.
        .{ ".a{fill:red;fill:lime!much}", tag },
        .{ ":root{fill:red}", "<svg/>" },
        .{ "svg:root{fill:red}svg{fill:lime}", "<svg/>" },
        .{ ".a:root{fill:red}.a{fill:lime}", "<svg class='a'/>" },
        .{ "rect{fill:red}:root{fill:lime}.a:root{fill:lime}", tag },
        .{ ".a{fill:red}.a:hover,.a:Focus,.a::before,.a:root:active{fill:lime}", tag },
        // The tag that a state of its own would be for, as `:root` is.
        .{ "svg{fill:red}svg:visited,svg:focus-within,svg:focus-visible{fill:lime}", "<svg/>" },
    }) |case| {
        const style = try test_style(case[0], case[1]);
        errdefer std.debug.print("{s}\n", .{case[0]});
        try std.testing.expectEqual(red, style.fill.color);
    }
    for ([_][]const u8{
        "rect:not(.b){fill:red}",          "rect:first-of-type{fill:red}",
        ".a:hover:nth-child(2){fill:red}", ".a/**/{fill:red}",
        ".a{fill:re/**/d}",
    }) |sheet| try std.testing.expectError(error.Unsupported, test_style(sheet, tag));
    // What is not understood, for something that is not drawn anyway.
    const moving = "rect{fill:red}rect:nth-child(2){animation-delay:1s}g > rect{cursor:help}";
    try std.testing.expectEqual(red, (try test_style(moving, tag)).fill.color);
    for ([_][]const u8{ ".a{fill:red/*}", "@media print{/*}" }) |sheet|
        try std.testing.expectError(error.Damaged, test_style(sheet, tag));
}

test "svg_style: a tone may be in any unit of angles, and in nothing else" {
    const cyan: Color = .{ 0, 255, 255, 255 };
    for ([_][]const u8{
        "hsl(180 100% 50%)",        "hsl(180deg, 100%, 50%)",      "hsl(.5turn 100% 50%)",
        "hsl(200grad 100% 50%)",    "hsl(3.14159265rad 100% 50%)", "hsl(-0.5TURN 100% 50%)",
        "hsla(1.5turn,100%,50%,1)",
    }) |value| try std.testing.expectEqual(cyan, parse_color(value).?);
    for ([_][]const u8{
        "hsl(180px 100% 50%)", "hsl(50% 100% 50%)", "hsl(3e38turn 100% 50%)",
    }) |value| try std.testing.expectEqual(null, parse_color(value));
}

test "svg_style: what is said last of each effect counts, and of no other one" {
    const Case = struct { is_beyond: bool, sheet: []const u8 = "", tag: []const u8 };
    for ([_]Case{
        .{ .is_beyond = false, .tag = "<g filter='url(#a)' style='filter:none'/>" },
        .{ .is_beyond = true, .tag = "<g filter='none' style='filter:url(#a)'/>" },
        .{ .is_beyond = false, .sheet = "g{filter:none}", .tag = "<g filter='url(#a)'/>" },
        .{ .is_beyond = false, .sheet = "g{mask:url(#a)}", .tag = "<g style='mask:none'/>" },
        .{
            .is_beyond = true,
            .sheet = "g{mask:url(#a)!important}",
            .tag = "<g style='mask:none'/>",
        },
        .{ .is_beyond = false, .tag = "<g style='filter:url(#a);filter:none'/>" },
        .{ .is_beyond = true, .tag = "<g style='filter:none;filter:url(#a)'/>" },
        // The mask is still there.
        .{ .is_beyond = true, .tag = "<g filter='url(#a)' mask='url(#a)' style='filter:none'/>" },
        .{ .is_beyond = false, .tag = "<g clip-path='circle(1)' style='clip-path:url(#a)'/>" },
        .{ .is_beyond = false, .tag = "<g style='transform:scale(2);transform:none'/>" },
        .{ .is_beyond = false, .tag = "<g filter='url(#a)' style='filter:inherit'/>" },
        .{
            .is_beyond = false,
            .tag = "<g mix-blend-mode='screen' style='mix-blend-mode:normal'/>",
        },
    }) |case| {
        const style = try test_style(case.sheet, case.tag);
        try std.testing.expectEqual(case.is_beyond, style.own.is_beyond());
    }
}

test "svg_style: an arrow at one end stays when the other end has none" {
    for ([_]struct { bool, []const u8 }{
        .{ true, "<path marker-start='url(#a)' marker-end='none'/>" },
        .{ true, "<path marker-end='none' marker-start='url(#a)'/>" },
        .{ true, "<path style='marker-start:url(#a);marker-mid:none;marker-end:none'/>" },
        .{ true, "<path style='marker:none;marker-end:url(#a)'/>" },
        .{ false, "<path style='marker-end:url(#a);marker:none'/>" },
        .{ false, "<path marker-end='url(#a)' style='marker-end:none'/>" },
    }) |case| {
        const style = try test_style("", case[1]);
        try std.testing.expectEqual(case[0], style.has_markers());
    }
}

test "svg_style: a word is the same with small and capital letters" {
    var prng: stdx.Prng = .init(1);
    for ([_][]const u8{
        "fill:none",                        "fill:url(#A) red",
        "fill:currentcolor",                "fill-rule:evenodd",
        "clip-rule:evenodd",                "clip-path:url(#A)",
        "clip-path:url(#A);clip-path:none", "clip-path:circle(1)",
        "stroke:none",                      "stroke-linecap:round",
        "stroke-linecap:square",            "stroke-linejoin:bevel",
        "stroke-linejoin:round",            "stroke-width:2pt",
        "stroke-dasharray:none",            "visibility:hidden",
        "visibility:visible",               "display:none",
        "paint-order:stroke",               "paint-order:fill stroke",
        "stop-color:red!important",         "opacity:.5;opacity:unset",
        "filter:url(#A)",                   "filter:none",
        "mask:url(#A)",                     "mask:none",
        "vector-effect:none",               "mix-blend-mode:normal",
        "mix-blend-mode:screen",            "transform:none",
        "marker:url(#A)",                   "marker-end:url(#A)",
        "marker-mid:none",                  "fill-rule:evenodd;fill-rule:nonzero",
    }) |said| {
        var room: [128]u8 = undefined;
        const small = try std.fmt.bufPrint(&room, "<g visibility='hidden' style='{s}'/>", .{said});
        const wanted = try test_style("", small);
        for (0..8) |_| {
            var mixed_room: [128]u8 = undefined;
            const mixed = mixed_room[0..small.len];
            var is_word_now = false;
            for (mixed, small) |*to, letter| {
                // What comes after a colon, and not the name before it.
                if (letter == ':') is_word_now = true;
                if (letter == ';' or letter == '\'') is_word_now = false;
                const is_large = is_word_now and prng.chance(50);
                to.* = if (is_large) std.ascii.toUpper(letter) else letter;
            }
            errdefer std.debug.print("{s}\n", .{mixed});
            try std.testing.expectEqualDeep(wanted, try test_style("", mixed));
        }
    }
}
