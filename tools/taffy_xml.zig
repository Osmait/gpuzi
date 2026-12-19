//! Reads the little XML that Taffy generates: elements, attributes between double quotes and text.
//! Anything else is an error, so that nothing of a case can be lost in silence.

const std = @import("std");

pub const Element = struct {
    tag: []const u8,
    /// Everything between the name and the end of the tag.
    attributes: []const u8,
    text: []const u8 = "",
    parent: ?u32,
};

pub const Attribute = struct { name: []const u8, value: []const u8 };

/// Goes over the attributes of one element.
pub const AttributeIterator = struct {
    rest: []const u8,

    pub fn next(iterator: *AttributeIterator) !?Attribute {
        const text = std.mem.trim(u8, iterator.rest, " \n");
        if (text.len == 0) return null;
        const middle = std.mem.indexOf(u8, text, "=\"") orelse return error.BadAttribute;
        const start = middle + 2;
        const end = std.mem.indexOfScalarPos(u8, text, start, '"') orelse
            return error.BadAttribute;
        iterator.rest = text[end + 1 ..];
        return .{ .name = text[0..middle], .value = text[start..end] };
    }
};

pub fn attribute(element: Element, name: []const u8) !?[]const u8 {
    var iterator: AttributeIterator = .{ .rest = element.attributes };
    while (try iterator.next()) |found| {
        if (std.mem.eql(u8, found.name, name)) return found.value;
    }
    return null;
}

/// Every element, each parent before its children and the children in their order.
pub fn parse(arena: std.mem.Allocator, text: []const u8) ![]const Element {
    if (std.mem.indexOfAny(u8, text, "&!?") != null) return error.UnknownSyntax;
    var elements: std.ArrayList(Element) = .empty;
    var open: ?u32 = null;
    var rest = text;
    while (std.mem.indexOfScalar(u8, rest, '<')) |start| {
        const between = std.mem.trim(u8, rest[0..start], " \n");
        if (between.len > 0) {
            const inside = &elements.items[open orelse return error.TextOutside];
            if (inside.text.len > 0) return error.MixedText;
            inside.text = between;
        }
        const end = std.mem.indexOfScalarPos(u8, rest, start, '>') orelse return error.OpenTag;
        const tag = rest[start + 1 .. end];
        rest = rest[end + 1 ..];
        if (std.mem.startsWith(u8, tag, "/")) {
            const closed = elements.items[open orelse return error.WrongClose];
            if (!std.mem.eql(u8, closed.tag, tag[1..])) return error.WrongClose;
            open = closed.parent;
            continue;
        }
        const is_empty = std.mem.endsWith(u8, tag, "/");
        const inside = if (is_empty) tag[0 .. tag.len - 1] else tag;
        const space = std.mem.indexOfScalar(u8, inside, ' ') orelse inside.len;
        try elements.append(arena, .{
            .tag = inside[0..space],
            .attributes = inside[space..],
            .parent = open,
        });
        if (!is_empty) open = @intCast(elements.items.len - 1);
    }
    if (open != null) return error.NotClosed;
    if (std.mem.trim(u8, rest, " \n").len > 0) return error.TextOutside;
    return elements.items;
}

test "taffy xml: elements, attributes and text" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const text = "<a x=\"1\" y=\"2 3\">\n<b/><c>\n hi\n</c></a>\n";
    const elements = try parse(arena.allocator(), text);
    try std.testing.expectEqual(3, elements.len);
    try std.testing.expectEqualStrings("2 3", (try attribute(elements[0], "y")).?);
    try std.testing.expectEqual(null, try attribute(elements[0], "z"));
    try std.testing.expectEqualStrings("hi", elements[2].text);
    try std.testing.expectEqual(0, elements[2].parent.?);
    const Wrong = struct { []const u8, anyerror };
    const wrong = [_]Wrong{
        .{ "<a>", error.NotClosed },
        .{ "<a></b>", error.WrongClose },
        .{ "</a>", error.WrongClose },
        .{ "<a/>b", error.TextOutside },
        .{ "<a><b/>c<b/>d</a>", error.MixedText },
        .{ "&amp;", error.UnknownSyntax },
    };
    for (wrong) |sample| {
        try std.testing.expectError(sample[1], parse(arena.allocator(), sample[0]));
    }
}
