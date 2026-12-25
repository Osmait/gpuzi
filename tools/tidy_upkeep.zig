//! Rules that keep the code easy to change (ADR 0144). They look at every Zig file at once, because
//! what is not used, or is written twice, is only seen from all of them.

const std = @import("std");
const registry = @import("registry.zig");
const tidy = @import("tidy.zig");
const tree_rules = @import("tidy_tree.zig");
const File = tidy.File;
const Report = tidy.Report;

/// More than this and nobody has the whole file in their head.
const file_lines_max = 2_000;
/// Two pieces of code that are equal for so many tokens, some fifteen lines, are one that has to be
/// changed twice. Shorter ones are often equal by chance, and joining them makes both worse.
pub const repeated_tokens = 120;

const Code = struct {
    file: File,
    /// The number of each token, the same for the same text everywhere.
    words: []const u32,
    /// Where each token starts.
    starts: []const u32,

    fn line(code: Code, index: usize) usize {
        return 1 + std.mem.countScalar(u8, code.file.text[0..code.starts[index]], '\n');
    }
};

const Words = std.StringArrayHashMapUnmanaged(u32);

pub fn check(arena: std.mem.Allocator, files: []const File, report: *Report) !void {
    // How many times each text appears. The names of the functions are looked up in it.
    var words: Words = .empty;
    var codes: std.ArrayList(Code) = .empty;
    for (files) |file| {
        if (!std.mem.endsWith(u8, file.path, ".zig")) continue;
        if (!is_generated(file.path)) check_length(file, report);
        try codes.append(arena, try read(arena, file, &words));
    }
    for (codes.items) |code| check_unused(code, words, report);
    try check_repeated(arena, codes.items, report);
    for (files) |file| {
        if (std.mem.eql(u8, file.path, faults_path)) try check_faults(arena, file, files, report);
    }
}

pub const faults_path = "tests/faults.zon";

/// A fault that fits its file no longer would only be known when all of them are tried, which takes
/// long.
fn check_faults(
    arena: std.mem.Allocator,
    list: File,
    files: []const File,
    report: *Report,
) !void {
    var diagnostics: std.zon.parse.Diagnostics = undefined;
    const faults = try std.zon.parse.fromSlice([]const registry.Fault, .{
        .gpa = arena,
        .arena = arena,
        .source = list.text,
        .diagnostics = &diagnostics,
    });
    for (faults) |fault| {
        const note = try note_of(arena, fault, files) orelse continue;
        const quoted = try std.fmt.allocPrint(arena, "\"{s}\"", .{fault.name});
        const start = std.mem.indexOf(u8, list.text, quoted) orelse 0;
        const line = 1 + std.mem.countScalar(u8, list.text[0..start], '\n');
        report.add(.stale_fault, list.path, line, note);
    }
}

fn note_of(arena: std.mem.Allocator, fault: registry.Fault, files: []const File) !?[]const u8 {
    const folder = try std.fmt.allocPrint(arena, "src/{s}/", .{fault.layer});
    var text: ?[]const u8 = null;
    for (files) |file| {
        if (!std.mem.startsWith(u8, file.path, folder)) continue;
        const name = file.path[folder.len..];
        if (std.mem.eql(u8, name, fault.file)) {
            text = file.text;
        } else if (std.mem.endsWith(u8, name, fault.file)) {
            // The copy of the layer leaves out all the files that end so.
            return "the name of another file of the layer ends like the one of this fault";
        }
    }
    const count = std.mem.count(u8, text orelse return "its file is not there", fault.find);
    return if (count == 1) null else "what it changes has to be in its file exactly once";
}

/// Tables that a tool writes, and cases that come from somewhere else.
fn is_generated(path: []const u8) bool {
    return std.mem.endsWith(u8, path, "_tables.zig") or std.mem.endsWith(u8, path, "_cases.zig");
}

fn check_length(file: File, report: *Report) void {
    const lines = std.mem.countScalar(u8, file.text, '\n');
    if (lines <= file_lines_max) return;
    report.add(.file_length, file.path, lines, "longer than 2,000 lines; split what stands alone");
}

fn read(arena: std.mem.Allocator, file: File, words: *Words) !Code {
    var list: std.ArrayList(u32) = .empty;
    var starts: std.ArrayList(u32) = .empty;
    var tokenizer: std.zig.Tokenizer = .init(file.text);
    while (true) {
        const token = tokenizer.next();
        if (token.tag == .eof) break;
        if (token.tag == .doc_comment or token.tag == .container_doc_comment) continue;
        const text = file.text[token.loc.start..token.loc.end];
        // `@field(value, "name")` uses a name too.
        const is_string = token.tag == .string_literal and text.len > 2;
        const found = try words.getOrPut(arena, if (is_string) text[1 .. text.len - 1] else text);
        if (!found.found_existing) found.value_ptr.* = 0;
        found.value_ptr.* += 1;
        try list.append(arena, @intCast(found.index));
        try starts.append(arena, @intCast(token.loc.start));
    }
    return .{ .file = file, .words = list.items, .starts = starts.items };
}

/// A function whose name is nowhere else. One of the public API has at least its test.
fn check_unused(code: Code, words: Words, report: *Report) void {
    const function = words.getIndex("fn") orelse return;
    for (code.words, 0..) |word, index| {
        if (word != function or index + 1 == code.words.len) continue;
        const named = code.words[index + 1];
        if (words.values()[named] > 1) continue;
        const name = words.keys()[named];
        if (!std.ascii.isAlphabetic(name[0]) and name[0] != '_') continue;
        // The program starts there, and what is exported is used from outside.
        if (std.mem.eql(u8, name, "main")) continue;
        if (index > 0 and std.mem.eql(u8, words.keys()[code.words[index - 1]], "export")) continue;
        const note = "nothing uses this function, not even a test";
        report.add(.unused_function, code.file.path, code.line(index), note);
    }
}

const Place = struct { code: u32, index: u32 };

/// Only what goes in an app. Tests say the same thing many times, and it is easier to read so.
fn is_compared(path: []const u8) bool {
    const layer = tree_rules.layer_of(path) orelse return false;
    if (std.mem.eql(u8, layer, "simulator") or is_generated(path)) return false;
    return std.mem.indexOf(u8, std.fs.path.basename(path), "test") == null;
}

fn check_repeated(arena: std.mem.Allocator, codes: []const Code, report: *Report) !void {
    var seen: std.AutoHashMapUnmanaged(u64, Place) = .empty;
    for (codes, 0..) |code, number| {
        if (!is_compared(code.file.path)) continue;
        var index: usize = 0;
        while (index + repeated_tokens <= code.words.len) {
            const piece = code.words[index..][0..repeated_tokens];
            const place: Place = .{ .code = @intCast(number), .index = @intCast(index) };
            const found = try seen.getOrPut(arena, std.hash.Wyhash.hash(0, std.mem.asBytes(piece)));
            if (!found.found_existing) found.value_ptr.* = place;
            const size = equal_size(codes, found.value_ptr.*, place);
            if (size == 0) {
                index += 1;
                continue;
            }
            const first = codes[found.value_ptr.code];
            const format = "{d} tokens as in {s}:{d}; write them once";
            const note = try std.fmt.allocPrint(arena, format, .{
                size, first.file.path, first.line(found.value_ptr.index),
            });
            report.add(.repeated_code, code.file.path, code.line(index), note);
            index += size;
        }
    }
}

/// How many tokens are the same from both places, or zero when they are too few or one is inside
/// the other, as in a row of values that are equal.
fn equal_size(codes: []const Code, first: Place, second: Place) usize {
    const left = codes[first.code].words[first.index..];
    const right = codes[second.code].words[second.index..];
    if (first.code == second.code and second.index - first.index < repeated_tokens) return 0;
    const size = std.mem.indexOfDiff(u32, left, right) orelse return right.len;
    return if (size < repeated_tokens) 0 else size;
}
