//! Makes `src/text/unicode_tables.zig` from the files of Unicode.
//!
//! Usage: unicode_tables DIRECTORY OUTPUT, where DIRECTORY has the files compressed with gzip.
//! The same files always give the same bytes: `zig build ci` makes the tables again and compares.

const std = @import("std");
const gzip = @import("gzip.zig");
const properties = @import("properties");

const codes_count = properties.codes_count;
const Properties = properties.Properties;

/// Where every file must say that it comes from.
const version = "18.0.0";
/// These are not scripts, so they come first and `unicode.zig` can tell them apart.
const special_scripts = [_][]const u8{ "Zyyy", "Zinh", "Zzzz" };
const scripts_max = 192;
const sets_max = 256;
const ScriptSet = std.StaticBitSet(scripts_max);

/// One line of a file: some codes and the values after them.
const Row = struct {
    first: u32,
    last: u32,
    fields: [2][]const u8,
};

/// Goes over the lines that have data. A line `# @missing:` has the value of the codes that the
/// file leaves out, and comes out as one more row when `missing` is set.
const Rows = struct {
    lines: std.mem.SplitIterator(u8, .scalar),
    missing: bool,

    fn init(text: []const u8, missing: bool) Rows {
        return .{ .lines = std.mem.splitScalar(u8, text, '\n'), .missing = missing };
    }

    fn next(rows: *Rows) !?Row {
        const mark = "# @missing: ";
        while (rows.lines.next()) |line| {
            const is_missing = std.mem.startsWith(u8, line, mark);
            if (is_missing != rows.missing) continue;
            const start = if (is_missing) line[mark.len..] else line;
            const end = std.mem.indexOfScalar(u8, start, '#') orelse start.len;
            const data = std.mem.trim(u8, start[0..end], " \t\r");
            if (data.len == 0) continue;
            return try parse(data);
        }
        return null;
    }

    fn parse(data: []const u8) !Row {
        var parts = std.mem.splitScalar(u8, data, ';');
        const codes = std.mem.trim(u8, parts.first(), " ");
        var row: Row = .{ .first = 0, .last = 0, .fields = .{ "", "" } };
        for (&row.fields) |*field| field.* = std.mem.trim(u8, parts.next() orelse "", " ");
        if (row.fields[0].len == 0) return error.RowWithoutValue;
        if (std.mem.indexOf(u8, codes, "..")) |at| {
            row.first = try std.fmt.parseInt(u32, codes[0..at], 16);
            row.last = try std.fmt.parseInt(u32, codes[at + 2 ..], 16);
        } else {
            row.first = try std.fmt.parseInt(u32, codes, 16);
            row.last = row.first;
        }
        if (row.first > row.last or row.last >= codes_count) return error.WrongCodes;
        return row;
    }
};

const Maker = struct {
    arena: std.mem.Allocator,
    io: std.Io,
    directory: []const u8,
    all: []Properties,
    /// Four letters each. The place in the list is the number of the script.
    scripts: std.ArrayList([]const u8) = .empty,
    sets: std.ArrayList(ScriptSet) = .empty,
    brackets: std.ArrayList([2]u32) = .empty,

    fn read(maker: *Maker, name: []const u8) ![]const u8 {
        const text = try gzip.read(maker.arena, maker.io, maker.directory, name);
        const head = text[0 .. std.mem.indexOfScalar(u8, text, '\n') orelse text.len];
        // The files about emoji have the version of Unicode some lines below.
        const is_right = std.mem.indexOf(u8, head, version) != null or
            std.mem.indexOf(u8, text[0..@min(text.len, 1_000)], "Version: " ++ version) != null;
        if (!is_right) {
            std.debug.print("{s} is not of Unicode {s}\n", .{ name, version });
            return error.OtherVersion;
        }
        return text;
    }

    /// Writes `field` of every code, first from what the file says of missing codes.
    fn fill(maker: *Maker, comptime field: []const u8, name: []const u8) !void {
        const Value = @FieldType(Properties, field);
        const text = try maker.read(name);
        for ([_]bool{ true, false }) |missing| {
            var rows: Rows = .init(text, missing);
            while (try rows.next()) |row| {
                const value = find(Value, row.fields[0]) orelse {
                    std.debug.print("{s}: `{s}` is unknown\n", .{ name, row.fields[0] });
                    return error.UnknownValue;
                };
                for (maker.all[row.first .. row.last + 1]) |*each| @field(each, field) = value;
            }
        }
    }

    fn fill_line_break(maker: *Maker, categories: []const [2]u8) !void {
        const text = try maker.read("LineBreak.txt");
        for (maker.all) |*each| each.line = .al;
        var rows: Rows = .init(text, false);
        while (try rows.next()) |row| {
            for (row.first..row.last + 1) |code| {
                maker.all[code].line = line_class(row.fields[0], categories[code]) orelse
                    return error.UnknownValue;
            }
        }
    }

    /// Rule LB1 of UAX #14.
    fn line_class(name: []const u8, category: [2]u8) ?properties.LineClass {
        const is_mark = is_any(&category, &.{ "Mn", "Mc" });
        if (is_any(name, &.{ "AI", "SG", "XX" })) return .al;
        if (is_any(name, &.{"SA"})) return if (is_mark) .cm else .al;
        if (is_any(name, &.{"CJ"})) return .ns;
        return find(properties.LineClass, name);
    }

    fn fill_categories(maker: *Maker) ![]const [2]u8 {
        const categories = try maker.arena.alloc([2]u8, codes_count);
        @memset(categories, "Cn".*);
        const text = try maker.read("DerivedGeneralCategory.txt");
        var rows: Rows = .init(text, false);
        while (try rows.next()) |row| {
            if (row.fields[0].len != 2) return error.UnknownValue;
            @memset(categories[row.first .. row.last + 1], row.fields[0][0..2].*);
        }
        for (maker.all, categories) |*each, *category| {
            each.mark = is_any(category, &.{ "Mn", "Mc", "Me" });
            each.initial_quote = is_any(category, &.{"Pi"});
            each.final_quote = is_any(category, &.{"Pf"});
        }
        return categories;
    }

    fn fill_width(maker: *Maker) !void {
        const text = try maker.read("EastAsianWidth.txt");
        var rows: Rows = .init(text, false);
        while (try rows.next()) |row| {
            const is_wide = is_any(row.fields[0], &.{ "F", "W", "H" });
            for (maker.all[row.first .. row.last + 1]) |*each| each.east_asian = is_wide;
        }
    }

    fn fill_conjuncts(maker: *Maker) !void {
        const text = try maker.read("DerivedCoreProperties.txt");
        var rows: Rows = .init(text, false);
        while (try rows.next()) |row| {
            if (!std.mem.eql(u8, row.fields[0], "InCB")) continue;
            const value = find(properties.Conjunct, row.fields[1]) orelse
                return error.UnknownValue;
            for (maker.all[row.first .. row.last + 1]) |*each| each.conjunct = value;
        }
    }

    fn fill_emoji(maker: *Maker, categories: []const [2]u8) !void {
        const text = try maker.read("emoji-data.txt");
        var rows: Rows = .init(text, false);
        while (try rows.next()) |row| {
            const name = row.fields[0];
            for (row.first..row.last + 1) |code| {
                const each = &maker.all[code];
                if (std.mem.eql(u8, name, "Emoji")) each.emoji = true;
                if (std.mem.eql(u8, name, "Emoji_Presentation")) each.emoji_presentation = true;
                if (std.mem.eql(u8, name, "Emoji_Modifier")) each.emoji_modifier = true;
                if (std.mem.eql(u8, name, "Emoji_Modifier_Base")) each.emoji_modifier_base = true;
                if (!std.mem.eql(u8, name, "Extended_Pictographic")) continue;
                each.pictograph = true;
                each.pictograph_reserved = std.mem.eql(u8, &categories[code], "Cn");
            }
        }
    }

    fn fill_brackets(maker: *Maker) !void {
        const text = try maker.read("BidiBrackets.txt");
        var rows: Rows = .init(text, false);
        while (try rows.next()) |row| {
            if (row.first != row.last) return error.WrongCodes;
            const is_open = std.mem.eql(u8, row.fields[1], "o");
            maker.all[row.first].bracket = if (is_open) .open else .close;
            const other = try std.fmt.parseInt(u32, row.fields[0], 16);
            if (is_open) try maker.brackets.append(maker.arena, .{ row.first, other });
        }
    }

    fn read_script_names(maker: *Maker) !void {
        for (special_scripts) |name| try maker.scripts.append(maker.arena, name);
        const text = try maker.read("PropertyValueAliases.txt");
        var lines = std.mem.splitScalar(u8, text, '\n');
        while (lines.next()) |line| {
            if (!std.mem.startsWith(u8, line, "sc ;")) continue;
            const name = std.mem.trim(u8, line["sc ;".len..][0..5], " ");
            if (name.len != 4) return error.UnknownValue;
            if (is_any(name, &special_scripts)) continue;
            // It stands for Hiragana and Katakana together, and no character has it.
            if (is_any(name, &.{"Hrkt"})) continue;
            try maker.scripts.append(maker.arena, name);
        }
        if (maker.scripts.items.len > scripts_max) return error.TooManyScripts;
    }

    fn script_of(maker: *const Maker, name: []const u8) !u8 {
        for (maker.scripts.items, 0..) |script, index| {
            if (std.mem.eql(u8, script, name)) return @intCast(index);
        }
        return error.UnknownScript;
    }

    fn fill_scripts(maker: *Maker) !void {
        const unknown = try maker.script_of("Zzzz");
        for (maker.all) |*each| each.script = unknown;
        const aliases = try maker.read("PropertyValueAliases.txt");
        const text = try maker.read("Scripts.txt");
        var rows: Rows = .init(text, false);
        while (try rows.next()) |row| {
            const script = try maker.script_of(try short_name(aliases, row.fields[0]));
            for (maker.all[row.first .. row.last + 1]) |*each| each.script = script;
        }
        try maker.sets.append(maker.arena, .empty);
        const extensions = try maker.read("ScriptExtensions.txt");
        rows = .init(extensions, false);
        while (try rows.next()) |row| {
            const set = try maker.set_of(row.fields[0]);
            for (maker.all[row.first .. row.last + 1]) |*each| each.script_set = set;
        }
    }

    fn set_of(maker: *Maker, names: []const u8) !u8 {
        var set: ScriptSet = .empty;
        var parts = std.mem.tokenizeScalar(u8, names, ' ');
        while (parts.next()) |name| set.set(try maker.script_of(name));
        for (maker.sets.items, 0..) |other, index| {
            if (other.eql(set)) return @intCast(index);
        }
        if (maker.sets.items.len == sets_max) return error.TooManySets;
        try maker.sets.append(maker.arena, set);
        return @intCast(maker.sets.items.len - 1);
    }
};

/// `Scripts.txt` says `Latin`, and everybody else `Latn`.
fn short_name(aliases: []const u8, long: []const u8) ![]const u8 {
    var lines = std.mem.splitScalar(u8, aliases, '\n');
    while (lines.next()) |line| {
        if (!std.mem.startsWith(u8, line, "sc ;")) continue;
        var fields = std.mem.tokenizeAny(u8, line, " ;");
        _ = fields.next();
        const short = fields.next() orelse return error.UnknownScript;
        if (std.mem.eql(u8, fields.next() orelse "", long)) return short;
    }
    return error.UnknownScript;
}

fn is_any(text: []const u8, names: []const []const u8) bool {
    for (names) |name| if (std.mem.eql(u8, text, name)) return true;
    return false;
}

/// The value that Unicode calls `name`. It writes `ALetter` or `Hebrew_Letter`, and we `a_letter`
/// and `hebrew_letter`.
fn find(comptime Enum: type, name: []const u8) ?Enum {
    if (Enum == properties.BidiClass) {
        // What is said of missing codes uses the long names.
        if (is_any(name, &.{"Left_To_Right"})) return .l;
        if (is_any(name, &.{"Right_To_Left"})) return .r;
        if (is_any(name, &.{"Arabic_Letter"})) return .al;
        if (is_any(name, &.{"European_Terminator"})) return .et;
    }
    for (std.enums.values(Enum)) |value| {
        if (is_same_name(@tagName(value), name)) return value;
    }
    return null;
}

fn is_same_name(ours: []const u8, theirs: []const u8) bool {
    var left = std.mem.tokenizeScalar(u8, ours, '_');
    var rest = theirs;
    while (left.next()) |part| {
        if (std.mem.startsWith(u8, rest, "_")) rest = rest[1..];
        if (!std.ascii.startsWithIgnoreCase(rest, part)) return false;
        rest = rest[part.len..];
    }
    return rest.len == 0;
}

/// Equal blocks are kept once.
const Blocks = struct {
    values: std.ArrayList(u16) = .empty,

    fn add(blocks: *Blocks, arena: std.mem.Allocator, block: []const u16) !u16 {
        const count = blocks.values.items.len / block.len;
        for (0..count) |index| {
            const other = blocks.values.items[index * block.len ..][0..block.len];
            if (std.mem.eql(u16, other, block)) return @intCast(index);
        }
        try blocks.values.appendSlice(arena, block);
        return @intCast(count);
    }
};

const Tables = struct {
    records: std.ArrayList(u64) = .empty,
    bottom: Blocks = .{},
    middle: Blocks = .{},
    top: std.ArrayList(u16) = .empty,

    fn build(arena: std.mem.Allocator, all: []const Properties) !Tables {
        const bottom_size = 1 << properties.bottom_bits;
        const middle_size = 1 << properties.middle_bits;
        var tables: Tables = .{};
        var middle: [middle_size]u16 = undefined;
        var bottom: [bottom_size]u16 = undefined;
        for (0..codes_count / bottom_size) |block| {
            for (&bottom, all[block * bottom_size ..][0..bottom_size]) |*place, each| {
                place.* = try tables.record(arena, @bitCast(each));
            }
            middle[block % middle_size] = try tables.bottom.add(arena, &bottom);
            if (block % middle_size != middle_size - 1) continue;
            try tables.top.append(arena, try tables.middle.add(arena, &middle));
        }
        return tables;
    }

    fn record(tables: *Tables, arena: std.mem.Allocator, value: u64) !u16 {
        const found = std.mem.indexOfScalar(u64, tables.records.items, value);
        if (found) |index| return @intCast(index);
        try tables.records.append(arena, value);
        return @intCast(tables.records.items.len - 1);
    }

    fn size(tables: *const Tables, maker: *const Maker) usize {
        const halves = tables.bottom.values.items.len + tables.middle.values.items.len;
        return tables.records.items.len * @sizeOf(u64) + halves * @sizeOf(u16) +
            tables.top.items.len + maker.sets.items.len * @sizeOf([3]u64) +
            maker.brackets.items.len * @sizeOf([2]u16);
    }
};

fn write_numbers(
    writer: *std.Io.Writer,
    comptime name: []const u8,
    comptime Number: type,
    numbers: anytype,
) !void {
    try writer.print("\npub const {s} = [{d}]{s}{{\n", .{
        name,
        numbers.len,
        @typeName(Number),
    });
    // So that a line has at most 100 columns, also after `zig fmt` aligns the numbers.
    const per_line = if (Number == u64) 4 else 12;
    for (numbers, 0..) |number, index| {
        const format = if (Number == u64) "0x{x:0>16}," else "{d},";
        try writer.print(format, .{number});
        try writer.writeAll(if (index % per_line == per_line - 1) "\n" else " ");
    }
    try writer.writeAll("\n};\n");
}

fn write_tables(writer: *std.Io.Writer, maker: *const Maker, tables: *const Tables) !void {
    try writer.print(
        \\//! What Unicode {s} says about each character, {d} bytes in all.
        \\//!
        \\//! Made by `tools/unicode_tables.zig`. Do not edit it: run `zig build unicode-tables`.
        \\
        \\pub const version = "{s}";
        \\
        \\/// Each one has the name of its code in ISO 15924. The first three are not scripts.
        \\pub const Script = enum(u8) {{
        \\
    , .{ version, tables.size(maker), version });
    for (maker.scripts.items) |name| {
        try writer.print("{c}{s},\n", .{ std.ascii.toLower(name[0]), name[1..] });
    }
    try writer.writeAll("};\n\n/// One bit for each script, where several use the character.\n");
    try writer.print("pub const script_sets = [{d}][3]u64{{\n", .{maker.sets.items.len});
    for (maker.sets.items) |set| {
        const words = set_words(set);
        const format = ".{{ 0x{x:0>16}, 0x{x:0>16}, 0x{x:0>16} }},\n";
        try writer.print(format, .{ words[0], words[1], words[2] });
    }
    try writer.writeAll("};\n\n/// What opens, and what closes it.\n");
    try writer.print("pub const brackets = [{d}][2]u16{{\n", .{maker.brackets.items.len});
    for (maker.brackets.items) |pair| {
        const format = ".{{ 0x{x:0>4}, 0x{x:0>4} }},\n";
        try writer.print(format, .{ @as(u16, @intCast(pair[0])), @as(u16, @intCast(pair[1])) });
    }
    try writer.writeAll("};\n");
    try write_numbers(writer, "records", u64, tables.records.items);
    try write_numbers(writer, "top", u8, tables.top.items);
    try write_numbers(writer, "middle", u16, tables.middle.values.items);
    try write_numbers(writer, "bottom", u16, tables.bottom.values.items);
}

fn set_words(set: ScriptSet) [3]u64 {
    var words: [3]u64 = @splat(0);
    var iterator = set.iterator(.{});
    while (iterator.next()) |bit| words[bit / 64] |= @as(u64, 1) << @intCast(bit % 64);
    return words;
}

pub fn main(init: std.process.Init) !void {
    const arena = init.arena.allocator();
    const arguments = try init.minimal.args.toSlice(arena);
    if (arguments.len != 3) return error.WrongArguments;
    const all = try arena.alloc(Properties, codes_count);
    @memset(all, @as(Properties, @bitCast(@as(u64, 0))));
    var maker: Maker = .{ .arena = arena, .io = init.io, .directory = arguments[1], .all = all };
    const categories = try maker.fill_categories();
    try maker.fill("bidi", "DerivedBidiClass.txt");
    try maker.fill("grapheme", "GraphemeBreakProperty.txt");
    try maker.fill("word", "WordBreakProperty.txt");
    try maker.fill_line_break(categories);
    try maker.fill_width();
    try maker.fill_conjuncts();
    try maker.fill_emoji(categories);
    try maker.fill_brackets();
    try maker.read_script_names();
    try maker.fill_scripts();

    const tables: Tables = try .build(arena, all);
    if (tables.middle.values.items.len >> properties.middle_bits > 256) return error.TopTooSmall;
    var text: std.Io.Writer.Allocating = .init(arena);
    try write_tables(&text.writer, &maker, &tables);
    // As `zig fmt` would leave it, because `zig build ci` checks the format of every file.
    const tree: std.zig.Ast = try .parse(arena, try text.toOwnedSliceSentinel(0), .{});
    if (tree.errors.len > 0) return error.MadeSomethingThatDoesNotParse;
    const result = try tree.renderAlloc(arena);
    try std.Io.Dir.cwd().writeFile(init.io, .{ .sub_path = arguments[2], .data = result });
}
