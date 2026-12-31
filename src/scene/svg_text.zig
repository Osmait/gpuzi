//! The text of an SVG file: its tags and attributes, and the numbers inside of them. Nothing is
//! copied: every name and value is a part of the file.

const std = @import("std");
const stdx = @import("stdx");
const assert = stdx.assert;

pub const Error = error{Damaged};

pub const Tag = struct {
    /// Without the prefix that the file gives to SVG. Another one stays, and then it is the name of
    /// no element of SVG.
    name: []const u8,
    /// Between the name and the end of the tag.
    attributes: []const u8,
    attribute_count: u32,
    /// It has no content and no closing tag.
    is_empty: bool,
    /// Where its content starts.
    end: u32,

    pub fn get(tag: Tag, name: []const u8) ?[]const u8 {
        var attributes: Attributes = .{ .bytes = tag.attributes };
        // They were checked when the tag was read.
        while (attributes.next() catch unreachable) |attribute| {
            if (std.mem.eql(u8, attribute.name, name)) return attribute.value;
        }
        return null;
    }

    /// With any prefix: SVG has no two attributes that differ only in that.
    fn get_older(tag: Tag, name: []const u8) ?[]const u8 {
        var attributes: Attributes = .{ .bytes = tag.attributes };
        while (attributes.next() catch unreachable) |attribute| {
            const colon = std.mem.indexOfScalar(u8, attribute.name, ':') orelse continue;
            if (std.mem.eql(u8, attribute.name[colon + 1 ..], name)) return attribute.value;
        }
        return null;
    }

    /// Whether something here is said in another place, with a name that the file made up, or with
    /// the number of a letter. Nothing here is copied, so neither can be read. Those of its spaces
    /// and of what is only for people do not count.
    pub fn has_own_reference(tag: Tag) bool {
        var attributes: Attributes = .{ .bytes = tag.attributes };
        while (attributes.next() catch unreachable) |attribute| {
            if (std.mem.startsWith(u8, attribute.name, "xmlns")) continue;
            const is_read = !is_for_people(attribute.name);
            var parts = std.mem.splitScalar(u8, attribute.value, '&');
            _ = parts.next();
            while (parts.next()) |part| {
                if (!is_known(part) or (is_read and is_letter(part))) return true;
            }
        }
        return false;
    }

    fn is_for_people(name: []const u8) bool {
        if (std.mem.indexOfScalar(u8, name, ':') != null) return true;
        for ([_][]const u8{ "aria-", "data-", "id", "class", "title" }) |known| {
            if (std.mem.startsWith(u8, name, known)) return true;
        }
        return false;
    }

    /// Whether it is the number of a letter, a digit or a sign that a number or a color may have.
    fn is_letter(reference: []const u8) bool {
        const end = std.mem.indexOfScalar(u8, reference, ';') orelse return false;
        if (end < 2 or reference[0] != '#') return false;
        const is_hexadecimal = reference[1] == 'x';
        const digits = reference[if (is_hexadecimal) 2 else 1..end];
        const base: u8 = if (is_hexadecimal) 16 else 10;
        const code = std.fmt.parseInt(u32, digits, base) catch return false;
        return code > ' ' and code < 0x7f;
    }

    fn is_known(reference: []const u8) bool {
        for ([_][]const u8{"#"} ++ words) |known| {
            if (std.mem.startsWith(u8, reference, known)) return true;
        }
        return false;
    }

    /// The names of characters that every file may use.
    const words = [_][]const u8{ "amp;", "lt;", "gt;", "quot;", "apos;" };

    /// The prefix that the first tag of a file gives to the names of SVG. Null when it is the first
    /// tag of something else. Its own name still has its prefix here.
    pub fn prefix_of_file(root: Tag) ?[]const u8 {
        if (std.mem.eql(u8, root.name, "svg")) return root.declared(null) orelse usual_prefix;
        const colon = std.mem.indexOfScalar(u8, root.name, ':') orelse return null;
        if (!std.mem.eql(u8, root.name[colon + 1 ..], "svg")) return null;
        const prefix = root.name[0..colon];
        // Many files use this one and do not say what it is.
        return if (std.mem.eql(u8, prefix, usual_prefix)) prefix else root.declared(prefix);
    }

    /// The one that `xmlns` says here that is of SVG: this one, or the first one.
    fn declared(tag: Tag, wanted: ?[]const u8) ?[]const u8 {
        const start = "xmlns:";
        var attributes: Attributes = .{ .bytes = tag.attributes };
        while (attributes.next() catch unreachable) |attribute| {
            if (!std.mem.startsWith(u8, attribute.name, start)) continue;
            const prefix = attribute.name[start.len..];
            if (wanted) |one| if (!std.mem.eql(u8, prefix, one)) continue;
            if (std.mem.eql(u8, attribute.value, "http://www.w3.org/2000/svg")) return prefix;
        }
        return null;
    }

    /// The name after `#`, in the attribute of today or in the older one, whose prefix is chosen
    /// by each file.
    pub fn target(tag: Tag) ?[]const u8 {
        const value = tag.get("href") orelse tag.get_older("href") orelse return null;
        const name = trim(value);
        return if (name.len > 1 and name[0] == '#') name[1..] else null;
    }
};

/// Whether the semicolon that comes after this ends the name of a character, such as `&quot;`.
pub fn ends_word(before: []const u8) bool {
    inline for (Tag.words) |word| {
        if (std.mem.endsWith(u8, before, "&" ++ word[0 .. word.len - 1])) return true;
    }
    return false;
}

pub const Attribute = struct { name: []const u8, value: []const u8 };

pub const Attributes = struct {
    bytes: []const u8,
    at: u32 = 0,

    pub fn next(attributes: *Attributes) Error!?Attribute {
        const bytes = attributes.bytes;
        attributes.skip_space();
        if (attributes.at == bytes.len) return null;
        const start = attributes.at;
        while (attributes.at < bytes.len and is_of_name(bytes[attributes.at])) attributes.at += 1;
        const name = bytes[start..attributes.at];
        if (name.len == 0) return error.Damaged;
        attributes.skip_space();
        if (attributes.at == bytes.len or bytes[attributes.at] != '=') return error.Damaged;
        attributes.at += 1;
        attributes.skip_space();
        if (attributes.at == bytes.len) return error.Damaged;
        const quote = bytes[attributes.at];
        if (quote != '"' and quote != '\'') return error.Damaged;
        const first = attributes.at + 1;
        const last = std.mem.indexOfScalarPos(u8, bytes, first, quote) orelse return error.Damaged;
        attributes.at = @intCast(last + 1);
        return .{ .name = name, .value = bytes[first..last] };
    }

    fn skip_space(attributes: *Attributes) void {
        while (attributes.at < attributes.bytes.len and
            is_space(attributes.bytes[attributes.at])) attributes.at += 1;
    }
};

pub const Token = union(enum) {
    open: Tag,
    /// The name of what is closed.
    close: []const u8,
};

/// The tags of a file, one after the other. Text, comments and declarations are passed over.
pub const Tags = struct {
    bytes: []const u8,
    at: u32 = 0,
    /// Of the names of SVG, without its colon. Empty when no name has any.
    prefix: []const u8 = usual_prefix,

    pub fn next(tags: *Tags) Error!?Token {
        while (std.mem.indexOfScalarPos(u8, tags.bytes, tags.at, '<')) |start| {
            const rest = tags.bytes[start..];
            if (std.mem.startsWith(u8, rest, "<!--")) {
                try tags.pass(start + 4, "-->");
            } else if (std.mem.startsWith(u8, rest, "<![CDATA[")) {
                try tags.pass(start + 9, "]]>");
            } else if (std.mem.startsWith(u8, rest, "<?")) {
                try tags.pass(start + 2, "?>");
            } else if (std.mem.startsWith(u8, rest, "<!")) {
                try tags.pass_declaration(start + 2);
            } else if (std.mem.startsWith(u8, rest, "</")) {
                try tags.pass(start + 2, ">");
                return .{ .close = tags.own_name(trim(tags.bytes[start + 2 .. tags.at - 1])) };
            } else {
                return .{ .open = try tags.read_tag(@intCast(start + 1)) };
            }
        }
        tags.at = @intCast(tags.bytes.len);
        return null;
    }

    /// After the closing tag of an element whose opening tag was just read.
    pub fn skip(tags: *Tags, tag: Tag) Error!void {
        try tags.enter(tag);
        if (tag.is_empty) return;
        var depth: u32 = 1;
        while (depth > 0) {
            switch (try tags.next() orelse return error.Damaged) {
                .open => |inner| depth += @intFromBool(!inner.is_empty),
                .close => depth -= 1,
            }
        }
    }

    /// To what is inside of a tag. A style sheet is text up to its end, whatever is in it.
    pub fn enter(tags: *Tags, tag: Tag) Error!void {
        tags.at = tag.end;
        if (tag.is_empty or !std.mem.eql(u8, tag.name, "style")) return;
        const end = std.mem.indexOfPos(u8, tags.bytes, tag.end, "</");
        tags.at = @intCast(end orelse return error.Damaged);
    }

    fn pass(tags: *Tags, from: usize, end: []const u8) Error!void {
        const found = std.mem.indexOfPos(u8, tags.bytes, from, end) orelse return error.Damaged;
        tags.at = @intCast(found + end.len);
    }

    /// `<!DOCTYPE`, which may have declarations of its own between brackets.
    fn pass_declaration(tags: *Tags, from: usize) Error!void {
        var depth: u32 = 0;
        var quote: ?u8 = null;
        for (tags.bytes[from..], from..) |byte, at| {
            if (quote) |open| {
                if (byte == open) quote = null;
                continue;
            }
            switch (byte) {
                '"', '\'' => quote = byte,
                '[' => depth += 1,
                ']' => depth -|= 1,
                '>' => if (depth == 0) {
                    tags.at = @intCast(at + 1);
                    return;
                },
                else => {},
            }
        }
        return error.Damaged;
    }

    fn read_tag(tags: *Tags, start: u32) Error!Tag {
        const bytes = tags.bytes;
        var at = start;
        while (at < bytes.len and is_of_name(bytes[at])) at += 1;
        if (at == start) return error.Damaged;
        const name = bytes[start..at];
        const first = at;
        var quote: ?u8 = null;
        while (at < bytes.len) : (at += 1) {
            if (quote) |open| {
                if (bytes[at] == open) quote = null;
            } else switch (bytes[at]) {
                '"', '\'' => quote = bytes[at],
                '>' => break,
                '<' => return error.Damaged,
                else => {},
            }
        }
        if (at >= bytes.len) return error.Damaged;
        const is_empty = at > first and bytes[at - 1] == '/';
        const attributes = bytes[first .. at - @intFromBool(is_empty)];
        var check: Attributes = .{ .bytes = attributes };
        var attribute_count: u32 = 0;
        while (try check.next()) |_| attribute_count += 1;
        const tag: Tag = .{
            .name = tags.own_name(name),
            .attributes = attributes,
            .attribute_count = attribute_count,
            .is_empty = is_empty,
            .end = at + 1,
        };
        try tags.enter(tag);
        return tag;
    }

    fn own_name(tags: *const Tags, name: []const u8) []const u8 {
        const size = tags.prefix.len;
        if (size == 0 or name.len <= size or name[size] != ':') return name;
        return if (std.mem.startsWith(u8, name, tags.prefix)) name[size + 1 ..] else name;
    }
};

const usual_prefix = "svg";

pub fn is_space(byte: u8) bool {
    return byte == ' ' or byte == '\t' or byte == '\n' or byte == '\r' or byte == '\x0c';
}

/// Enough to tell names apart: what is not of ASCII is taken as a letter.
pub fn is_of_name(byte: u8) bool {
    return std.ascii.isAlphanumeric(byte) or byte >= 0x80 or
        byte == '-' or byte == '_' or byte == ':' or byte == '.';
}

pub fn trim(bytes: []const u8) []const u8 {
    return std.mem.trim(u8, bytes, " \t\n\r\x0c");
}

/// Numbers and words, as the attributes of SVG write them.
pub const Scanner = struct {
    bytes: []const u8,
    at: u32 = 0,

    pub fn is_done(scanner: *Scanner) bool {
        scanner.skip_space();
        return scanner.at == scanner.bytes.len;
    }

    pub fn peek(scanner: *const Scanner) ?u8 {
        return if (scanner.at < scanner.bytes.len) scanner.bytes[scanner.at] else null;
    }

    pub fn take(scanner: *Scanner, byte: u8) bool {
        if (scanner.peek() != byte) return false;
        scanner.at += 1;
        return true;
    }

    /// Some programs write the end of a line inside an attribute as a reference to it.
    pub fn skip_space(scanner: *Scanner) void {
        const references = [_][]const u8{
            "&#10;", "&#xA;", "&#xa;", "&#9;", "&#x9;", "&#13;", "&#xD;",
        };
        scan: while (scanner.peek()) |byte| {
            if (is_space(byte)) {
                scanner.at += 1;
                continue;
            }
            if (byte != '&') return;
            for (references) |reference| {
                if (!std.mem.startsWith(u8, scanner.bytes[scanner.at..], reference)) continue;
                scanner.at += @intCast(reference.len);
                continue :scan;
            }
            return;
        }
    }

    /// Spaces, and one comma between them.
    pub fn skip_comma(scanner: *Scanner) void {
        scanner.skip_space();
        if (scanner.take(',')) scanner.skip_space();
    }

    pub fn word(scanner: *Scanner) []const u8 {
        const start = scanner.at;
        while (scanner.peek()) |byte| {
            if (!std.ascii.isAlphanumeric(byte) and byte != '-') break;
            scanner.at += 1;
        }
        return scanner.bytes[start..scanner.at];
    }

    /// Null, and nothing is read, when there is no number here. One that is too large for the
    /// type is infinite, and whoever uses it has to refuse it.
    pub fn number(scanner: *Scanner) ?f32 {
        var at: usize = scanner.at;
        const bytes = scanner.bytes;
        const is_negative = at < bytes.len and bytes[at] == '-';
        if (at < bytes.len and (bytes[at] == '-' or bytes[at] == '+')) at += 1;
        var value: f64 = 0;
        var digits: u32 = 0;
        var power: i32 = 0;
        while (at < bytes.len and std.ascii.isDigit(bytes[at])) : (at += 1) {
            value = value * 10 + @as(f64, @floatFromInt(bytes[at] - '0'));
            digits += 1;
        }
        if (at < bytes.len and bytes[at] == '.') {
            at += 1;
            while (at < bytes.len and std.ascii.isDigit(bytes[at])) : (at += 1) {
                digits += 1;
                // More digits than these change nothing.
                if (power < -18) continue;
                value = value * 10 + @as(f64, @floatFromInt(bytes[at] - '0'));
                power -= 1;
            }
        }
        if (digits == 0) return null;
        if (exponent(bytes, &at)) |found| power += found;
        const scaled = value * std.math.pow(f64, 10, @floatFromInt(power));
        scanner.at = @intCast(at);
        return @floatCast(if (is_negative) -scaled else scaled);
    }

    /// `e` starts one only when a number follows: in `1em` it is a unit.
    fn exponent(bytes: []const u8, at: *usize) ?i32 {
        var next = at.*;
        if (next == bytes.len or (bytes[next] != 'e' and bytes[next] != 'E')) return null;
        next += 1;
        const is_negative = next < bytes.len and bytes[next] == '-';
        if (next < bytes.len and (bytes[next] == '-' or bytes[next] == '+')) next += 1;
        if (next == bytes.len or !std.ascii.isDigit(bytes[next])) return null;
        var value: i32 = 0;
        while (next < bytes.len and std.ascii.isDigit(bytes[next])) : (next += 1) {
            value = @min(value * 10 + (bytes[next] - '0'), 400);
        }
        at.* = next;
        return if (is_negative) -value else value;
    }

    /// `per_cent` is what 100% is.
    pub fn length(scanner: *Scanner, per_cent: f32) ?f32 {
        const start = scanner.at;
        const value = scanner.number() orelse return null;
        if (scanner.take('%')) return value / 100 * per_cent;
        const unit = scanner.word();
        const units = [_]struct { []const u8, f32 }{
            .{ "", 1 },             .{ "px", 1 },           .{ "pt", 96.0 / 72.0 },
            .{ "pc", 16 },          .{ "mm", 96.0 / 25.4 }, .{ "cm", 96.0 / 2.54 },
            .{ "in", 96 },          .{ "em", 16 },          .{ "rem", 16 },
            .{ "q", 96.0 / 101.6 },
        };
        for (units) |known| {
            if (std.ascii.eqlIgnoreCase(unit, known[0])) return value * known[1];
        }
        scanner.at = start;
        return null;
    }
};

/// A whole attribute that is one length. Null when it is anything else.
pub fn length_of(value: ?[]const u8, per_cent: f32) ?f32 {
    var scanner: Scanner = .{ .bytes = trim(value orelse return null) };
    const found = scanner.length(per_cent) orelse return null;
    return if (scanner.is_done() and std.math.isFinite(found)) found else null;
}

test "svg_text: tags, their attributes, and what is passed over" {
    var tags: Tags = .{ .bytes =
        \\<?xml version="1.0"?><!DOCTYPE svg [ <!ENTITY a "<b>"> ]>
        \\<svg:svg a = "1 > 0" b='"'><!-- <no/> --><i:g/><![CDATA[<no/>]]><style> a <no b </style>
        \\<path d="M"/></svg:svg >
    };
    const root = (try tags.next()).?.open;
    try std.testing.expectEqualStrings("svg", root.name);
    try std.testing.expectEqualStrings("1 > 0", root.get("a").?);
    try std.testing.expectEqualStrings("\"", root.get("b").?);
    try std.testing.expectEqual(null, root.get("c"));
    try std.testing.expect(!root.has_own_reference());
    try std.testing.expectEqualStrings("i:g", (try tags.next()).?.open.name);
    const sheet = (try tags.next()).?.open;
    try std.testing.expectEqualStrings("style", (try tags.next()).?.close);
    try tags.skip(sheet);
    const path = (try tags.next()).?.open;
    try std.testing.expect(path.is_empty);
    try std.testing.expectEqualStrings("svg", (try tags.next()).?.close);
    try std.testing.expectEqual(null, try tags.next());
}

test "svg_text: what a tag points at is found with any prefix, and the one of today comes first" {
    const Case = struct { tag: []const u8, wanted: ?[]const u8 };
    for ([_]Case{
        .{ .tag = "<use href='#a'/>", .wanted = "a" },
        .{ .tag = "<use xlink:href=' #a '/>", .wanted = "a" },
        .{ .tag = "<use x:href='#b'/>", .wanted = "b" },
        .{ .tag = "<use x:href='#b' href='#a'/>", .wanted = "a" },
        .{ .tag = "<use x:hrefs='#b' xhref='#b'/>", .wanted = null },
        .{ .tag = "<use x:href='b'/>", .wanted = null },
    }) |case| {
        var tags: Tags = .{ .bytes = case.tag };
        const found = (try tags.next()).?.open.target();
        try std.testing.expectEqualDeep(case.wanted, found);
    }
}

test "svg_text: a name that the file made up is told apart" {
    for ([_][]const u8{ "<a b='&c;'/>", "<a b='&amp;&c;'/>", "<a b='&'/>" }) |bytes| {
        var tags: Tags = .{ .bytes = bytes };
        try std.testing.expect((try tags.next()).?.open.has_own_reference());
    }
    var tags: Tags = .{ .bytes = "<a xmlns:b='&c;' d='&#10;&amp;&quot;'/>" };
    try std.testing.expect(!(try tags.next()).?.open.has_own_reference());
}

test "svg_text: a name goes on through every letter that is not of ASCII" {
    // The bytes of these go from the lowest one to the highest one that a letter has.
    for ([_][]const u8{ "a\u{100}b", "\u{f0000}", "\u{7ff}" }) |name| {
        for (name) |byte| try std.testing.expect(is_of_name(byte));
    }
    for ("<>/='\" \n&;") |byte| try std.testing.expect(!is_of_name(byte));
}

test "svg_text: a tag that is not right is refused" {
    const wrong = [_][]const u8{
        "<",   "<a",     "<a b>", "<a b=>", "<a b=1>", "<a b=\"1>", "<a <b>", "<!-- ",
        "<?x", "<!D [>", "</a",   "< a>",
    };
    for (wrong) |bytes| {
        var tags: Tags = .{ .bytes = bytes };
        try std.testing.expectError(error.Damaged, tags.next());
    }
}

test "svg_text: numbers need nothing between them, and lengths know their units" {
    var scanner: Scanner = .{ .bytes = "1.5.5-3+2e1,1E-1&#10;7em" };
    for ([_]f32{ 1.5, 0.5, -3, 20, 0.1 }) |wanted| {
        scanner.skip_comma();
        try std.testing.expectEqual(wanted, scanner.number().?);
    }
    scanner.skip_comma();
    try std.testing.expectEqual(7 * 16, scanner.length(0).?);
    try std.testing.expect(scanner.is_done());
    try std.testing.expectEqual(25, length_of(" 50% ", 50).?);
    try std.testing.expectEqual(96, length_of("1in", 0).?);
    try std.testing.expectEqual(null, length_of("1 1", 0));
    try std.testing.expectEqual(null, length_of("1e999", 0));
    try std.testing.expectEqual(null, length_of("auto", 0));
    assert(length_of(null, 0) == null);
}
