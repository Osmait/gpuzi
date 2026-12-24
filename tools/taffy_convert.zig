//! Turns one case of Taffy into boxes as `taffy_format.zig` describes them, or says what it has
//! that the engine does not.
//!
//! An attribute that is not there has the default of CSS, after the style sheet of the fixtures:
//! every box is `display: flex` and `position: relative`. An attribute or a value that nobody
//! thought of is an error.

const std = @import("std");
const format = @import("taffy_format.zig");
const xml = @import("taffy_xml.zig");
const Element = xml.Element;
const Length = format.Length;
const Reason = format.Reason;

pub const Result = union(enum) { case: format.Case, left_out: Reason };

/// The attributes of one box, before joining the ones that depend on each other.
const Box = struct {
    node: format.Node = .{ .rect = @splat(0) },
    display: []const u8 = "flex",
    position: []const u8 = "static",
    content_box: bool = false,
    is_hidden: bool = false,
    row_gap: f32 = 0,
    column_gap: f32 = 0,
    /// It names a side of the page and not one of the box, which is another one only when the
    /// items or the lines go the other way round.
    names_side_along: bool = false,
    names_side_across: bool = false,
    names_own_side: bool = false,
    reason: ?Reason = null,

    /// With several reasons, the first one of the list is the one that counts.
    fn refuse(box: *Box, reason: Reason) void {
        const before = box.reason orelse reason;
        box.reason = if (@backingInt(reason) < @backingInt(before)) reason else before;
    }
};

const Name = enum {
    display,
    @"box-sizing",
    direction,
    @"writing-mode",
    position,
    @"flex-direction",
    @"flex-wrap",
    @"flex-line-count",
    @"overflow-x",
    @"overflow-y",
    @"scrollbar-width",
    @"align-items",
    @"align-self",
    @"align-content",
    @"justify-content",
    @"flex-grow",
    @"flex-shrink",
    @"flex-basis",
    width,
    height,
    @"min-width",
    @"min-height",
    @"max-width",
    @"max-height",
    @"aspect-ratio",
    @"row-gap",
    @"column-gap",
    @"margin-left",
    @"margin-top",
    @"margin-right",
    @"margin-bottom",
    @"padding-left",
    @"padding-top",
    @"padding-right",
    @"padding-bottom",
    @"border-left",
    @"border-top",
    @"border-right",
    @"border-bottom",
    left,
    top,
    right,
    bottom,
    @"grid-template-rows",
    @"grid-template-columns",
    @"grid-column-start",
    @"grid-column-end",
};

pub fn convert(arena: std.mem.Allocator, name: []const u8, text: []const u8) !Result {
    const elements = try xml.parse(arena, text);
    if (elements.len < 5) return error.NotACase;
    const tags = [_][]const u8{ "test", "viewport", "input" };
    for (tags, elements[0..tags.len]) |tag, element| {
        if (!std.mem.eql(u8, tag, element.tag)) return error.NotACase;
    }
    if (!std.mem.eql(u8, name, try required(elements[0], "name"))) return error.WrongName;
    const rounding = try required(elements[0], "use-rounding");
    const middle: u32 = for (elements, 0..) |element, index| {
        if (std.mem.eql(u8, element.tag, "expectations")) break @intCast(index);
    } else return error.NotACase;
    const boxes = try read_boxes(arena, elements[tags.len..middle], tags.len);
    const rects = elements[middle + 1 ..];
    if (rects.len != boxes.len) return error.WrongExpectations;
    const nodes = try arena.alloc(format.Node, boxes.len);
    var refused: Box = .{};
    for (nodes, boxes, rects) |*node, *box, rect| {
        if (box.reason) |reason| refused.refuse(reason);
        node.* = box.node;
        const parent = if (node.parent) |parent| parent + middle + 1 else middle;
        if (rect.parent != parent) return error.WrongExpectations;
        for (&node.rect, [_][]const u8{ "x", "y", "width", "height" }) |*number, side| {
            number.* = try std.fmt.parseFloat(f32, try required(rect, side));
        }
    }
    if (refused.reason) |reason| return .{ .left_out = reason };
    return .{ .case = .{
        .name = name,
        .rounded = std.mem.eql(u8, rounding, "true"),
        .viewport_width = try viewport_width(elements[1]),
        .nodes = nodes,
    } };
}

fn required(element: Element, name: []const u8) ![]const u8 {
    return try xml.attribute(element, name) orelse error.MissingAttribute;
}

fn viewport_width(element: Element) !?f32 {
    if (!std.mem.eql(u8, try required(element, "height"), "max-content")) return error.Viewport;
    const width = try required(element, "width");
    if (std.mem.eql(u8, width, "max-content")) return null;
    return switch (try length_of(width) orelse return error.Viewport) {
        .points => |points| points,
        .auto, .percent => error.Viewport,
    };
}

/// `first` is the index of the first box in the list of every element.
fn read_boxes(arena: std.mem.Allocator, elements: []const Element, first: u32) ![]Box {
    const boxes = try arena.alloc(Box, elements.len);
    for (boxes, elements, 0..) |*box, element, index| {
        box.* = .{};
        const is_box = std.mem.eql(u8, element.tag, "div") or std.mem.eql(u8, element.tag, "text");
        if (!is_box) return error.UnknownElement;
        if (index > 0) box.node.parent = element.parent.? - first;
        var iterator: xml.AttributeIterator = .{ .rest = element.attributes };
        while (try iterator.next()) |attribute| {
            const name = std.meta.stringToEnum(Name, attribute.name) orelse
                return error.UnknownAttribute;
            try apply(box, name, attribute.value);
        }
        read_text(box, element.text);
    }
    for (boxes) |*box| finish(box, boxes);
    return boxes;
}

fn apply(box: *Box, name: Name, value: []const u8) !void {
    switch (name) {
        .display => {
            const known = [_][]const u8{ "flex", "block", "grid", "none" };
            if (!is_one_of(value, &known)) return error.UnknownValue;
            box.display = value;
        },
        .@"box-sizing" => {
            if (!std.mem.eql(u8, value, "content-box")) return error.UnknownValue;
            box.content_box = true;
        },
        .direction => {
            if (!is_one_of(value, &.{ "ltr", "rtl" })) return error.UnknownValue;
            if (std.mem.eql(u8, value, "rtl")) box.refuse(.right_to_left);
        },
        .@"writing-mode" => box.refuse(.writing_mode),
        .position => {
            const known = [_][]const u8{ "relative", "absolute" };
            if (!is_one_of(value, &known)) return error.UnknownValue;
            box.position = value;
        },
        .@"overflow-x", .@"overflow-y" => {
            if (std.mem.eql(u8, value, "scroll")) return box.refuse(.scrollbar);
            if (!std.mem.eql(u8, value, "hidden")) return error.UnknownValue;
            box.is_hidden = true;
        },
        // The first two only matter with `balance` and with `overflow: scroll`. The ones of the
        // grid only inside a grid.
        .@"flex-line-count",
        .@"scrollbar-width",
        .@"grid-template-rows",
        .@"grid-template-columns",
        .@"grid-column-start",
        .@"grid-column-end",
        => {},
        .@"aspect-ratio" => box.node.aspect = try std.fmt.parseFloat(f32, value),
        .@"border-left", .@"border-top", .@"border-right", .@"border-bottom" => {
            if (try number_of(value, "px") != 0) box.refuse(.border);
        },
        .@"flex-direction",
        .@"flex-wrap",
        .@"align-items",
        .@"align-self",
        .@"align-content",
        .@"justify-content",
        => try apply_word(box, name, value),
        else => try apply_number(box, name, value),
    }
}

fn is_one_of(value: []const u8, known: []const []const u8) bool {
    for (known) |text| if (std.mem.eql(u8, value, text)) return true;
    return false;
}

fn apply_word(box: *Box, name: Name, value: []const u8) !void {
    const node = &box.node;
    const names_side = !std.mem.startsWith(u8, value, "flex-") and
        (std.mem.endsWith(u8, value, "start") or std.mem.endsWith(u8, value, "end"));
    switch (name) {
        .@"justify-content" => box.names_side_along = names_side,
        .@"align-items", .@"align-content" => box.names_side_across |= names_side,
        .@"align-self" => box.names_own_side = names_side,
        else => {},
    }
    switch (name) {
        .@"flex-direction" => {
            node.reverse = std.mem.endsWith(u8, value, "-reverse");
            const end = std.mem.indexOfScalar(u8, value, '-') orelse value.len;
            node.direction = try word(format.Direction, value[0..end]);
        },
        .@"flex-wrap" => {
            if (std.mem.eql(u8, value, "wrap-reverse")) {
                node.wrap = true;
                node.wrap_reverse = true;
                return;
            }
            if (std.mem.endsWith(u8, value, "balance")) return box.refuse(.balanced_lines);
            if (!std.mem.eql(u8, value, "wrap")) return error.UnknownValue;
            node.wrap = true;
        },
        .@"align-items", .@"align-self" => {
            const mode = try word(format.Align, without_overflow(box, value));
            if (name == .@"align-items") node.align_items = mode else node.align_self = mode;
        },
        .@"align-content" => {
            node.align_content = try word(format.AlignContent, without_overflow(box, value));
        },
        .@"justify-content" => {
            // In a flex container there is nothing to stretch along the line, and CSS says that
            // it starts at the start.
            const is_stretch = std.mem.eql(u8, value, "stretch");
            const mode = if (is_stretch) "start" else without_overflow(box, value);
            node.justify_content = try word(format.Justify, mode);
        },
        else => unreachable,
    }
}

/// `safe` changes what happens when something does not fit. `unsafe` is what we always do.
fn without_overflow(box: *Box, value: []const u8) []const u8 {
    if (std.mem.startsWith(u8, value, "unsafe ")) return value["unsafe ".len..];
    if (!std.mem.startsWith(u8, value, "safe ")) return value;
    box.refuse(.safe_alignment);
    return value["safe ".len..];
}

/// From left to right and without reversed directions, the three kinds of start are the same.
fn word(comptime Enum: type, value: []const u8) !Enum {
    var text = value;
    for ([_][]const u8{ "flex-", "self-" }) |prefix| {
        if (std.mem.startsWith(u8, text, prefix)) text = text[prefix.len..];
    }
    for (std.enums.values(Enum)) |tag| {
        const name = @tagName(tag);
        if (name.len != text.len) continue;
        const same = for (name, text) |ours, theirs| {
            if (ours != theirs and !(ours == '_' and theirs == '-')) break false;
        } else true;
        if (same) return tag;
    }
    return error.UnknownValue;
}

fn apply_number(box: *Box, name: Name, value: []const u8) !void {
    const node = &box.node;
    switch (name) {
        .@"flex-grow" => node.grow = try std.fmt.parseFloat(f32, value),
        .@"flex-shrink" => node.shrink = try std.fmt.parseFloat(f32, value),
        .@"flex-basis" => try set_size(box, &node.basis, value),
        .width => try set_size(box, &node.width, value),
        .height => try set_size(box, &node.height, value),
        .@"min-width" => try set_size(box, &node.min_width, value),
        .@"min-height" => try set_size(box, &node.min_height, value),
        .@"max-width" => try set_size(box, &node.max_width, value),
        .@"max-height" => try set_size(box, &node.max_height, value),
        .@"row-gap" => try set_spacing(box, &box.row_gap, value),
        .@"column-gap" => try set_spacing(box, &box.column_gap, value),
        .@"margin-left" => try set_margin(box, 0, value),
        .@"margin-top" => try set_margin(box, 1, value),
        .@"margin-right" => try set_margin(box, 2, value),
        .@"margin-bottom" => try set_margin(box, 3, value),
        .@"padding-left" => try set_spacing(box, &node.padding[0], value),
        .@"padding-top" => try set_spacing(box, &node.padding[1], value),
        .@"padding-right" => try set_spacing(box, &node.padding[2], value),
        .@"padding-bottom" => try set_spacing(box, &node.padding[3], value),
        .left => node.inset[0] = try length_of(value) orelse return error.UnknownValue,
        .top => node.inset[1] = try length_of(value) orelse return error.UnknownValue,
        .right => node.inset[2] = try length_of(value) orelse return error.UnknownValue,
        .bottom => node.inset[3] = try length_of(value) orelse return error.UnknownValue,
        else => unreachable,
    }
}

fn set_size(box: *Box, length: *Length, value: []const u8) !void {
    length.* = try length_of(value) orelse return box.refuse(.keyword_size);
}

fn set_margin(box: *Box, side: u32, value: []const u8) !void {
    const length = try length_of(value) orelse return error.UnknownValue;
    if (length == .percent) return box.refuse(.percent_spacing);
    box.node.margin[side] = length;
}

fn set_spacing(box: *Box, spacing: *f32, value: []const u8) !void {
    switch (try length_of(value) orelse return error.UnknownValue) {
        .auto => return error.UnknownValue,
        .points => |points| spacing.* = points,
        .percent => box.refuse(.percent_spacing),
    }
}

/// Null for the words that ask for the size of the content or of the parent.
fn length_of(value: []const u8) !?Length {
    if (std.mem.eql(u8, value, "auto")) return .auto;
    const words = [_][]const u8{
        "content", "fit-content", "max-content", "min-content", "stretch",
    };
    for (words) |text| if (std.mem.eql(u8, value, text)) return null;
    if (std.mem.endsWith(u8, value, "%")) return .{ .percent = try number_of(value, "%") };
    return .{ .points = try number_of(value, "px") };
}

fn number_of(value: []const u8, unit: []const u8) !f32 {
    if (!std.mem.endsWith(u8, value, unit)) return error.UnknownValue;
    return std.fmt.parseFloat(f32, value[0 .. value.len - unit.len]);
}

/// In the font of the fixtures every letter is 10 wide and 10 tall. Lines may only break at spaces
/// without width. A text without them is a rigid box, and needs no font to know its size.
fn read_text(box: *Box, text: []const u8) void {
    const space = "\u{200b}";
    var rest = text;
    while (std.mem.endsWith(u8, rest, space)) rest = rest[0 .. rest.len - space.len];
    if (rest.len == 0) return;
    for (rest) |letter| if (letter != 'H' and letter != 'X') return box.refuse(.breakable_text);
    box.node.content = .{ @floatFromInt(10 * rest.len), 10 };
}

/// What depends on several attributes or on the parent.
fn finish(box: *Box, boxes: []const Box) void {
    const node = &box.node;
    const index = box - @as([*]const Box, boxes.ptr);
    const has_children = for (boxes) |other| {
        if (other.node.parent == @as(u32, @intCast(index))) break true;
    } else false;
    const is_static = std.mem.eql(u8, box.position, "static");
    if (std.mem.eql(u8, box.position, "absolute")) node.position = .absolute;
    if (is_static) {
        // It has no say in where it is, and the absolute boxes inside look further up.
        node.inset = @splat(.auto);
        for (boxes) |other| {
            const is_inside = other.node.parent == @as(u32, @intCast(index));
            if (is_inside and std.mem.eql(u8, other.position, "absolute")) {
                box.refuse(.distant_containing_block);
            }
        }
    } else if (node.position == .flow) {
        for (node.inset) |inset| if (inset != .auto) box.refuse(.moved_in_flow);
    }
    if (node.reverse and box.names_side_along) box.refuse(.side_of_the_page);
    if (node.wrap_reverse and box.names_side_across) box.refuse(.side_of_the_page);
    if (node.parent) |parent| {
        if (boxes[parent].node.wrap_reverse and box.names_own_side) box.refuse(.side_of_the_page);
    }
    if (std.mem.eql(u8, box.display, "grid")) box.refuse(.grid);
    if (std.mem.eql(u8, box.display, "none")) box.refuse(.display_none);
    // Without children, how they would be arranged makes no difference.
    if (std.mem.eql(u8, box.display, "block") and has_children) box.refuse(.block);

    node.gap = box.column_gap;
    if (box.row_gap != box.column_gap) node.row_gap = box.row_gap;
    if (box.content_box) {
        const along = if (node.parent) |parent| boxes[parent].node.direction else .row;
        include_padding(box, along);
    }
    // What clips its content may be smaller than it: `min-width: auto` is then zero.
    if (box.is_hidden and node.min_width == .auto) node.min_width = .{ .points = 0 };
    if (box.is_hidden and node.min_height == .auto) node.min_height = .{ .points = 0 };
}

fn include_padding(box: *Box, along: format.Direction) void {
    const node = &box.node;
    const across = node.padding[0] + node.padding[2];
    const down = node.padding[1] + node.padding[3];
    for ([_]*Length{ &node.width, &node.min_width, &node.max_width }) |length| {
        widen(box, length, across);
    }
    for ([_]*Length{ &node.height, &node.min_height, &node.max_height }) |length| {
        widen(box, length, down);
    }
    widen(box, &node.basis, if (along == .row) across else down);
}

fn widen(box: *Box, length: *Length, padding: f32) void {
    switch (length.*) {
        .auto => {},
        .points => |points| length.* = .{ .points = points + padding },
        .percent => if (padding != 0) box.refuse(.percent_without_padding),
    }
}

/// A case with one box inside another, and what each one says besides.
fn convert_pair(arena: std.mem.Allocator, outer: []const u8, inner: []const u8) !Result {
    const text = try std.fmt.allocPrint(arena,
        \\<test name="a" use-rounding="true">
        \\<viewport width="max-content" height="max-content"/>
        \\<input><div {s}><div {s}/></div></input>
        \\<expectations><node x="0" y="0" width="9" height="8">
        \\<node x="1" y="2" width="3" height="4"/></node></expectations></test>
    , .{ outer, inner });
    return convert(arena, "a", text);
}

test "taffy convert: sizes of the content get the padding" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const padding = "box-sizing=\"content-box\" position=\"relative\" padding-left=\"1px\" " ++
        "padding-top=\"2px\" padding-right=\"4px\" padding-bottom=\"8px\"";
    const sizes = padding ++ " width=\"10px\" max-height=\"20px\" flex-basis=\"30px\"";
    const column = "flex-direction=\"column\" margin-left=\"auto\"";
    const nodes = (try convert_pair(arena.allocator(), column, sizes)).case.nodes;
    try std.testing.expectEqual(format.Direction.column, nodes[0].direction);
    try std.testing.expectEqual(Length.auto, nodes[0].margin[0]);
    try std.testing.expectEqual(format.Node{
        .parent = 0,
        .padding = .{ 1, 2, 4, 8 },
        .width = .{ .points = 15 },
        .max_height = .{ .points = 30 },
        .basis = .{ .points = 40 },
        .rect = .{ 1, 2, 3, 4 },
    }, nodes[1]);
    // Without saying `content-box`, they already have it.
    const same = (try convert_pair(arena.allocator(), "", "padding-left=\"1px\" width=\"10px\""));
    try std.testing.expectEqual(Length{ .points = 10 }, same.case.nodes[1].width);
}

test "taffy convert: what the engine does not have is refused by name" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const Sample = struct { reason: Reason, outer: []const u8 = "", inner: []const u8 = "" };
    const samples = [_]Sample{
        .{ .reason = .right_to_left, .inner = "direction=\"rtl\"" },
        .{ .reason = .grid, .outer = "display=\"grid\"" },
        .{ .reason = .block, .outer = "display=\"block\"" },
        .{ .reason = .display_none, .inner = "display=\"none\"" },
        .{ .reason = .writing_mode, .inner = "writing-mode=\"vertical-lr\"" },
        .{ .reason = .border, .inner = "border-top=\"1px\"" },
        .{ .reason = .scrollbar, .inner = "overflow-x=\"scroll\"" },
        .{ .reason = .balanced_lines, .outer = "flex-wrap=\"balance\"" },
        .{ .reason = .safe_alignment, .outer = "justify-content=\"safe end\"" },
        .{ .reason = .percent_spacing, .inner = "margin-left=\"5%\"" },
        .{ .reason = .keyword_size, .inner = "width=\"max-content\"" },
        .{
            .reason = .percent_without_padding,
            .inner = "box-sizing=\"content-box\" width=\"5%\" padding-left=\"1px\"",
        },
        .{ .reason = .moved_in_flow, .inner = "position=\"relative\" top=\"1px\"" },
        .{ .reason = .distant_containing_block, .inner = "position=\"absolute\"" },
    };
    for (samples) |sample| {
        const result = try convert_pair(arena.allocator(), sample.outer, sample.inner);
        try std.testing.expectEqual(Result{ .left_out = sample.reason }, result);
    }
    // The same attributes when they ask for nothing special.
    const harmless = [_]Sample{
        .{ .reason = .block, .inner = "display=\"block\"" },
        .{ .reason = .border, .inner = "border-top=\"0px\"" },
        .{ .reason = .safe_alignment, .outer = "justify-content=\"unsafe end\"" },
    };
    for (harmless) |sample| {
        const result = try convert_pair(arena.allocator(), sample.outer, sample.inner);
        try std.testing.expect(result == .case);
    }
}

test "taffy convert: an unknown attribute or value is an error" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const unknown = convert_pair(arena.allocator(), "", "zoom=\"2\"");
    try std.testing.expectError(error.UnknownAttribute, unknown);
    for ([_][]const u8{ "width=\"2em\"", "display=\"table\"", "align-self=\"left\"" }) |inner| {
        const result = convert_pair(arena.allocator(), "", inner);
        try std.testing.expectError(error.UnknownValue, result);
    }
}

test "taffy convert: only a text that cannot break has a size" {
    var box: Box = .{};
    read_text(&box, "HHHH\u{200b}");
    try std.testing.expectEqual([2]f32{ 40, 10 }, box.node.content);
    try std.testing.expectEqual(null, box.reason);
    read_text(&box, "HH\u{200b}HH");
    try std.testing.expectEqual(Reason.breakable_text, box.reason);
}
