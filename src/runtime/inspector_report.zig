//! What the inspector says of an element, in words. Everything goes to memory of its own, because
//! what it comes from only lasts until the next frame.

const std = @import("std");
const core = @import("core");
const layout = @import("layout");
const scene = @import("scene");
const stdx = @import("stdx");
const SourceLines = @import("source_lines.zig").SourceLines;
const Place = @import("source_lines.zig").Place;
const assert = stdx.assert;

pub const around_max = 12;
pub const facts_max = 40;
const bytes_max = 16 << 10;

/// One of the elements around the chosen one.
pub const Step = struct { thing: core.Thing, title: []const u8, place: []const u8 };

pub const Fact = struct { name: []const u8, value: []const u8 };

pub const Report = struct {
    bytes: [bytes_max]u8 = undefined,
    used: u32 = 0,
    /// Null when nothing is chosen.
    thing: ?core.Thing = null,
    box: scene.Rect = .{ .x = 0, .y = 0, .width = 0, .height = 0 },
    margin: layout.Edges = .{},
    padding: layout.Edges = .{},
    title: []const u8 = "",
    /// The short path and the line.
    place: []const u8 = "",
    function: []const u8 = "",
    /// The whole path, for another program.
    file: []const u8 = "",
    line: u32 = 0,
    around: [around_max]Step = undefined,
    around_count: u32 = 0,
    facts: [facts_max]Fact = undefined,
    fact_count: u32 = 0,

    pub fn clear(report: *Report) void {
        report.used = 0;
        report.thing = null;
        report.around_count = 0;
        report.fact_count = 0;
        report.title = "";
        report.place = "";
        report.function = "";
        report.file = "";
    }

    /// As much as fits.
    fn write(report: *Report, comptime format: []const u8, values: anytype) []const u8 {
        const room = report.bytes[report.used..];
        const written = std.fmt.bufPrint(room, format, values) catch room;
        report.used += @intCast(written.len);
        return written;
    }

    fn add(report: *Report, name: []const u8, value: []const u8) void {
        if (report.fact_count == facts_max) return;
        report.facts[report.fact_count] = .{ .name = name, .value = value };
        report.fact_count += 1;
    }

    /// Everything about one element. `folder` is left out of the paths.
    pub fn fill(
        report: *Report,
        inspection: *const core.Inspection,
        store: *const core.Store,
        lines: *SourceLines,
        folder: []const u8,
        thing: core.Thing,
    ) void {
        report.clear();
        assert(inspection.has(thing));
        report.thing = thing;
        report.box = inspection.bounds(thing);
        report.title = report.title_of(inspection, store, thing);
        if (lines.find(inspection.origin(thing))) |place| {
            report.place = report.write("{s}:{d}", .{ short(place.file, folder), place.line });
            report.function = report.write("{s}", .{place.function});
            report.file = report.write("{s}", .{place.file});
            report.line = place.line;
        }
        var outer = inspection.outer(thing);
        while (outer) |one| : (outer = inspection.outer(one)) {
            if (report.around_count == around_max) break;
            const found: ?Place = lines.find(inspection.origin(one));
            report.around[report.around_count] = .{
                .thing = one,
                .title = report.title_of(inspection, store, one),
                .place = if (found) |place| report.write("{s}:{d}", .{
                    std.fs.path.basename(place.file),
                    place.line,
                }) else "",
            };
            report.around_count += 1;
        }
        report.add_facts(inspection, thing);
    }

    fn title_of(
        report: *Report,
        inspection: *const core.Inspection,
        store: *const core.Store,
        thing: core.Thing,
    ) []const u8 {
        const view = store.name_of(inspection.view(thing));
        const element = inspection.element(thing) orelse return view;
        if (element.view) |inside| {
            return report.write("place of {s}", .{store.name_of(inside)});
        }
        const what = if (element.text != null)
            "text"
        else if (element.image != .none)
            "image"
        else if (element.scroll != null)
            "scroll"
        else if (element.on_click != null)
            "button"
        else
            "box";
        if (inspection.is_first_of_view(thing)) return report.write("{s} · {s}", .{ view, what });
        return what;
    }

    fn add_facts(report: *Report, inspection: *const core.Inspection, thing: core.Thing) void {
        const box = report.box;
        report.add("size", report.write("{d} × {d}", .{ tenths(box.width), tenths(box.height) }));
        report.add("at", report.write("{d}, {d}", .{ tenths(box.x), tenths(box.y) }));
        const element = inspection.element(thing) orelse return;
        report.margin = element.style.margin;
        report.padding = element.style.padding;
        if (element.key != 0) report.add("key", report.write("{d}", .{element.key}));
        if (element.text) |text| {
            const is_private = if (element.keys) |keys| keys.is_private else false;
            report.add("text", if (is_private) "a secret" else report.excerpt(text.bytes));
            report.add_changed(core.Text.Style, &text.style, &.{});
        }
        report.add_changed(layout.Style, &element.style, &.{});
        report.add_changed(core.Element, element, &.{
            // Said above, or in another way.
            "key", "style", "text", "view", "on_click", "keys", "scroll", "paint", "image",
        });
        if (element.paint) |paint| report.add_changed(core.Paint, paint, &.{});
        if (element.on_click != null) report.add("on_click", "yes");
        if (element.keys) |keys| report.add_changed(core.Keys, keys, &.{});
    }

    fn excerpt(report: *Report, bytes: []const u8) []const u8 {
        const line = bytes[0 .. std.mem.indexOfScalar(u8, bytes, '\n') orelse bytes.len];
        var end = @min(line.len, 60);
        while (end > 0 and end < line.len and line[end] & 0xc0 == 0x80) end -= 1;
        const rest: []const u8 = if (end < bytes.len) "…" else "";
        return report.write("“{s}{s}”", .{ line[0..end], rest });
    }

    /// The fields that are not as they are when nobody says anything.
    fn add_changed(
        report: *Report,
        comptime T: type,
        value: *const T,
        comptime left_out: []const []const u8,
    ) void {
        const usual: T = .{};
        inline for (@typeInfo(T).@"struct".field_names) |name| {
            const field = @field(value, name);
            const is_left_out = comptime has_name(left_out, name);
            if (!is_left_out and !std.meta.eql(field, @field(usual, name))) {
                const start = report.used;
                report.write_value(@FieldType(T, name), &field);
                report.add(name, report.bytes[start..report.used]);
            }
        }
    }

    fn write_value(report: *Report, comptime T: type, value: *const T) void {
        const inside = switch (@typeInfo(T)) {
            .optional => |optional| optional.child,
            else => return report.write_known(T, value),
        };
        if (value.*) |*known| return report.write_known(inside, known);
        _ = report.write("none", .{});
    }

    fn write_known(report: *Report, comptime T: type, value: *const T) void {
        const is_one = T == scene.Color or T == core.Handler or @typeInfo(T) != .@"struct";
        if (is_one) return report.write_one(T, value);
        // Its fields that are not as usual, or all of them when it has no usual ones.
        const has_usual_ones = comptime has_usual(T);
        var is_first = true;
        inline for (@typeInfo(T).@"struct".field_names) |name| {
            // A copy, because some of them are only a bit.
            const field = @field(value, name);
            const is_usual = has_usual_ones and is_same_as_usual(T, name, &field);
            if (!is_usual) {
                _ = report.write("{s}{s} ", .{ if (is_first) "" else ", ", name });
                is_first = false;
                report.write_one(@FieldType(T, name), &field);
            }
        }
        if (is_first) _ = report.write("as usual", .{});
    }

    fn write_one(report: *Report, comptime T: type, value: *const T) void {
        if (T == scene.Color) {
            const color = value.*;
            const rgb = .{ color.red, color.green, color.blue };
            _ = report.write("#{x:0>2}{x:0>2}{x:0>2}", rgb);
            const part = @divFloor(@as(u32, color.alpha) * 100 + 127, 255);
            if (color.alpha != 255) _ = report.write(" at {d} %", .{part});
            return;
        }
        if (T == layout.Length) {
            switch (value.*) {
                .auto => _ = report.write("auto", .{}),
                .points => |points| _ = report.write("{d}", .{tenths(points)}),
                .percent => |percent| _ = report.write("{d} %", .{tenths(percent)}),
            }
            return;
        }
        switch (@typeInfo(T)) {
            .float => _ = report.write("{d}", .{@round(value.* * 1000) / 1000}),
            .int => _ = report.write("{d}", .{value.*}),
            .bool => _ = report.write("{s}", .{if (value.*) "yes" else "no"}),
            .@"enum" => _ = report.write("{s}", .{std.enums.tagName(T, value.*) orelse "?"}),
            // A function, or something that would take more than a line.
            else => _ = report.write("yes", .{}),
        }
    }
};

fn has_name(names: []const []const u8, name: []const u8) bool {
    for (names) |other| if (std.mem.eql(u8, name, other)) return true;
    return false;
}

fn is_same_as_usual(comptime T: type, comptime name: []const u8, value: anytype) bool {
    return std.meta.eql(value.*, @field(@as(T, .{}), name));
}

fn has_usual(comptime T: type) bool {
    for (@typeInfo(T).@"struct".field_attrs) |attrs| {
        if (attrs.default_value_ptr == null) return false;
    }
    return true;
}

fn tenths(value: f32) f32 {
    return @round(value * 10) / 10;
}

/// Without the folder that the program runs in, if it is there.
fn short(file: []const u8, folder: []const u8) []const u8 {
    if (folder.len == 0 or !std.mem.startsWith(u8, file, folder)) return file;
    return std.mem.trimStart(u8, file[folder.len..], "/");
}
