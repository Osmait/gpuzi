//! Writes the files of `tests/taffy` from the flexbox cases of Taffy.
//!
//! Usage: zig build taffy-cases -- DIRECTORY, with the repository of Taffy at `commit` in it:
//!
//!     curl -L https://codeload.github.com/DioxusLabs/taffy/tar.gz/COMMIT | tar xz
//!
//! Only its data is read. Nothing in it runs. Each fixture was laid out by Chrome in four ways:
//! with and without the padding in the sizes, and from left to right or the other way round.

const std = @import("std");
const convert = @import("taffy_convert.zig");
const format = @import("taffy_format.zig");

const url = "https://github.com/DioxusLabs/taffy";
const commit = "c74da34971bf2dceb597dedb937e7dbbf83a96dc";
const header =
    \\// Written by `zig build taffy-cases`. Do not edit.
    \\//
    \\// From the flexbox cases of Taffy, with the results that Chrome gave:
    \\//
++ "\n// " ++ url ++ "\n// commit " ++ commit ++ "\n" ++
    \\//
    \\// Copyright (c) 2018 Visly Inc.
    \\// Copyright (c) 2026 Taffy Authors
    \\// MIT license, in `tests/taffy/LICENSE`.
    \\
;
const file_size_max = 1 << 20;
const output = "tests/taffy";

const Files = struct {
    arena: std.mem.Allocator,
    io: std.Io,
    directory: std.Io.Dir,

    fn read(files: Files, fixture: []const u8, variant: []const u8) !convert.Result {
        const name = try std.fmt.allocPrint(files.arena, "{s}__{s}", .{ fixture, variant });
        const path = try std.fmt.allocPrint(files.arena, "tests/xml/flex/{s}.xml", .{name});
        const limit: std.Io.Limit = .limited(file_size_max);
        const text = try files.directory.readFileAlloc(files.io, path, files.arena, limit);
        return convert.convert(files.arena, name, text) catch |failure| {
            std.debug.print("{s}: {t}\n", .{ name, failure });
            return failure;
        };
    }

    fn write(files: Files, name: []const u8, text: []const u8) !void {
        const path = try std.fmt.allocPrint(files.arena, "{s}/{s}", .{ output, name });
        try std.Io.Dir.cwd().writeFile(files.io, .{ .sub_path = path, .data = text });
        std.debug.print("{s}: {d} bytes\n", .{ path, text.len });
    }
};

const Lists = struct {
    arena: std.mem.Allocator,
    cases: std.ArrayList(format.Case) = .empty,
    left_out: std.EnumArray(
        format.Reason,
        std.EnumArray(format.Variants, std.ArrayList([]const u8)),
    ) = .initFill(.initFill(.empty)),

    fn add(
        lists: *Lists,
        fixture: []const u8,
        boxes: format.Boxes,
        result: convert.Result,
    ) !void {
        switch (result) {
            .case => |case| {
                var named = case;
                named.name = fixture;
                named.boxes = boxes;
                try lists.cases.append(lists.arena, named);
            },
            .left_out => |reason| {
                try lists.refuse(fixture, format.variants_of(boxes), reason);
            },
        }
    }

    fn refuse(
        lists: *Lists,
        fixture: []const u8,
        variants: format.Variants,
        reason: format.Reason,
    ) !void {
        const list = lists.left_out.getPtr(reason).getPtr(variants);
        try list.append(lists.arena, fixture);
    }
};

pub fn main(init: std.process.Init) !void {
    const arena = init.arena.allocator();
    const arguments = try init.minimal.args.toSlice(arena);
    if (arguments.len != 2) return error.WrongArguments;
    var directory = try std.Io.Dir.cwd().openDir(init.io, arguments[1], .{});
    defer directory.close(init.io);
    const files: Files = .{ .arena = arena, .io = init.io, .directory = directory };
    const names = try list_names(files);
    var lists: Lists = .{ .arena = arena };
    for (try list_fixtures(arena, names)) |fixture| {
        for (format.suffixes.get(.right_to_left)) |variant| {
            const result = try files.read(fixture, variant);
            if (result != .left_out) return error.DirectionIgnored;
            if (result.left_out != .right_to_left) return error.DirectionIgnored;
        }
        try lists.refuse(fixture, .right_to_left, .right_to_left);
        const border_box = try files.read(fixture, "border_box_ltr");
        const content_box = try files.read(fixture, "content_box_ltr");
        if (are_same(border_box, content_box)) {
            try lists.add(fixture, .both, border_box);
        } else {
            try lists.add(fixture, .border_box, border_box);
            try lists.add(fixture, .content_box, content_box);
        }
    }
    try files.write("cases.zon", try cases_text(arena, lists.cases.items));
    try files.write("left_out.zon", try left_out_text(arena, &lists));
    const limit: std.Io.Limit = .limited(file_size_max);
    try files.write("LICENSE", try directory.readFileAlloc(init.io, "LICENSE", arena, limit));
    std.debug.print("{d} names, with digest 0x{x}\n", .{ names.len, format.digest_of(names) });
}

/// The name of every case, sorted.
fn list_names(files: Files) ![]const []const u8 {
    const options: std.Io.Dir.OpenOptions = .{ .iterate = true };
    var directory = try files.directory.openDir(files.io, "tests/xml/flex", options);
    defer directory.close(files.io);
    var names: std.ArrayList([]const u8) = .empty;
    var iterator = directory.iterate();
    while (try iterator.next(files.io)) |entry| {
        if (!std.mem.endsWith(u8, entry.name, ".xml")) return error.UnknownFile;
        const name = entry.name[0 .. entry.name.len - ".xml".len];
        try names.append(files.arena, try files.arena.dupe(u8, name));
    }
    std.mem.sort([]const u8, names.items, {}, struct {
        fn less_than(_: void, left: []const u8, right: []const u8) bool {
            return std.mem.order(u8, left, right) == .lt;
        }
    }.less_than);
    return names.items;
}

/// Each fixture has to be there in its four variants. `names` is sorted.
fn list_fixtures(arena: std.mem.Allocator, names: []const []const u8) ![]const []const u8 {
    const variants = [_][]const u8{
        "border_box_ltr", "border_box_rtl", "content_box_ltr", "content_box_rtl",
    };
    if (names.len == 0 or names.len % variants.len != 0) return error.MissingVariant;
    const fixtures = try arena.alloc([]const u8, names.len / variants.len);
    for (fixtures, 0..) |*fixture, index| {
        const group = names[index * variants.len ..][0..variants.len];
        const end = std.mem.indexOf(u8, group[0], "__border_box_ltr") orelse
            return error.MissingVariant;
        fixture.* = group[0][0..end];
        for (group, variants) |name, variant| {
            if (!std.mem.startsWith(u8, name, fixture.*)) return error.MissingVariant;
            if (!std.mem.eql(u8, name[end + 2 ..], variant)) return error.MissingVariant;
        }
    }
    return fixtures;
}

fn are_same(left: convert.Result, right: convert.Result) bool {
    if (left == .left_out and right == .left_out) return left.left_out == right.left_out;
    if (left != .case or right != .case) return false;
    const one = left.case;
    const other = right.case;
    if (one.nodes.len != other.nodes.len or one.rounded != other.rounded) return false;
    if (!std.meta.eql(one.viewport_width, other.viewport_width)) return false;
    for (one.nodes, other.nodes) |mine, theirs| if (!std.meta.eql(mine, theirs)) return false;
    return true;
}

fn cases_text(arena: std.mem.Allocator, cases: []const format.Case) ![]const u8 {
    var text: std.Io.Writer.Allocating = .init(arena);
    const writer = &text.writer;
    try writer.writeAll(header ++ ".{\n");
    for (cases) |case| {
        try writer.print("    .{{\n        .name = \"{s}\",\n", .{case.name});
        if (case.boxes != .both) try writer.print("        .boxes = .{t},\n", .{case.boxes});
        if (!case.rounded) try writer.writeAll("        .rounded = false,\n");
        if (case.viewport_width) |width| {
            try writer.print("        .viewport_width = {d},\n", .{width});
        }
        try writer.writeAll("        .nodes = .{\n");
        for (case.nodes) |node| {
            try writer.writeAll("            ");
            try write_node(writer, node);
            try writer.writeAll(",\n");
        }
        try writer.writeAll("        },\n    },\n");
    }
    try writer.writeAll("}\n");
    return text.written();
}

/// Only what differs from the defaults of CSS, in one line.
fn write_node(writer: *std.Io.Writer, node: format.Node) !void {
    const defaults: format.Node = .{ .rect = @splat(0) };
    try writer.writeAll(".{ ");
    inline for (@typeInfo(format.Node).@"struct".field_names) |name| {
        const is_last = comptime std.mem.eql(u8, name, "rect");
        const value = @field(node, name);
        if (is_last or !std.meta.eql(value, @field(defaults, name))) {
            try writer.writeAll("." ++ name ++ " = ");
            try write_value(writer, value);
            if (!is_last) try writer.writeAll(", ");
        }
    }
    try writer.writeAll(" }");
}

fn write_value(writer: *std.Io.Writer, value: anytype) !void {
    switch (@TypeOf(value)) {
        f32, u32 => try writer.print("{d}", .{value}),
        bool => try writer.print("{}", .{value}),
        ?u32, ?f32 => try writer.print("{?d}", .{value}),
        format.Length => try write_length(writer, value),
        ?format.Align => try writer.print(".{t}", .{value.?}),
        [2]f32, [4]f32 => {
            for (value, 0..) |number, index| {
                try writer.print("{s}{d}", .{ if (index == 0) ".{ " else ", ", number });
            }
            try writer.writeAll(" }");
        },
        [4]format.Length => {
            for (value, 0..) |length, index| {
                try writer.writeAll(if (index == 0) ".{ " else ", ");
                try write_length(writer, length);
            }
            try writer.writeAll(" }");
        },
        else => try writer.print(".{t}", .{value}),
    }
}

fn write_length(writer: *std.Io.Writer, length: format.Length) !void {
    switch (length) {
        .auto => try writer.writeAll(".auto"),
        .points => |points| try writer.print(".{{ .points = {d} }}", .{points}),
        .percent => |percent| try writer.print(".{{ .percent = {d} }}", .{percent}),
    }
}

fn left_out_text(arena: std.mem.Allocator, lists: *Lists) ![]const u8 {
    var text: std.Io.Writer.Allocating = .init(arena);
    const writer = &text.writer;
    try writer.writeAll(header ++ ".{\n");
    for (std.enums.values(format.Reason)) |reason| {
        var count: usize = 0;
        for (std.enums.values(format.Variants)) |variants| {
            const names = lists.left_out.getPtr(reason).get(variants).items;
            if (names.len == 0) continue;
            count += names.len * format.suffixes.get(variants).len;
            try writer.print("    .{{\n        .reason = .{t},\n", .{reason});
            try writer.print("        .variants = .{t},\n        .names = .{{\n", .{variants});
            for (names) |name| try writer.print("            \"{s}\",\n", .{name});
            try writer.writeAll("        },\n    },\n");
        }
        std.debug.print("{t}: {d}\n", .{ reason, count });
    }
    try writer.writeAll("}\n");
    return text.written();
}

test {
    _ = convert;
    _ = @import("taffy_xml.zig");
}
