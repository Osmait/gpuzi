//! Rules that look at one Zig file.

const std = @import("std");
const tidy = @import("tidy.zig");
const Ast = std.zig.Ast;
const File = tidy.File;
const Report = tidy.Report;

const columns_max = 100;
const function_lines_max = 70;

/// What a deterministic layer may not reach through `std`.
const ambient = [_][]const u8{ "Io", "Thread", "c", "fs", "heap", "http", "net", "os", "posix" };

pub fn check(arena: std.mem.Allocator, file: File, report: *Report) !void {
    check_lines(file, report);
    const tree = try Ast.parse(arena, file.text, .{});
    if (tree.errors.len > 0) {
        std.debug.print("{s}: does not parse\n", .{file.path});
        return error.SourceDoesNotParse;
    }
    check_tokens(file, &tree, report);
    for (0..tree.nodes.len) |position| {
        const node: Ast.Node.Index = @fromBackingInt(@as(u32, @intCast(position)));
        switch (tree.nodeTag(node)) {
            .fn_decl => check_function(file, &tree, node, report),
            .container_field, .container_field_init, .container_field_align => {
                check_field(file, &tree, node, report);
            },
            else => {},
        }
    }
}

fn check_lines(file: File, report: *Report) void {
    var lines = std.mem.splitScalar(u8, file.text, '\n');
    var number: u32 = 0;
    while (lines.next()) |line| {
        number += 1;
        const columns = std.unicode.utf8CountCodepoints(line) catch line.len;
        if (columns > columns_max) {
            report.add(.line_length, file.path, number, "longer than 100 columns");
        }
        // Multiline strings hold data, not comments.
        if (std.mem.startsWith(u8, std.mem.trimStart(u8, line, " "), "\\\\")) continue;
        const comment = std.mem.indexOf(u8, line, "//") orelse continue;
        const todo = std.mem.indexOf(u8, line[comment..], "TODO") orelse continue;
        if (!has_issue(line[comment + todo + "TODO".len ..])) {
            report.add(.todo_issue, file.path, number, "write `TODO(#12)`, with its issue");
        }
    }
}

fn has_issue(text: []const u8) bool {
    if (!std.mem.startsWith(u8, text, "(#")) return false;
    const end = std.mem.indexOfScalar(u8, text, ')') orelse return false;
    if (end == 2) return false;
    for (text[2..end]) |byte| if (!std.ascii.isDigit(byte)) return false;
    return true;
}

fn check_tokens(file: File, tree: *const Ast, report: *Report) void {
    const is_library = std.mem.startsWith(u8, file.path, "src/");
    for (0..tree.tokens.len) |position| {
        const token: Ast.TokenIndex = @intCast(position);
        if (follows(tree, token, &.{ "debug", ".", "assert" })) {
            const note = "undefined behavior in ReleaseFast; use `stdx.assert`";
            report.add(.debug_assert, file.path, line_of(tree, token), note);
        }
        if (is_library and follows(tree, token, &.{ "std", ".", "log" })) {
            const note = "an app cannot tell it from its own; use `stdx.log`";
            report.add(.log_scope, file.path, line_of(tree, token), note);
        }
        if (follows(tree, token, &.{ "@setFloatMode", "(", ".", "optimized" })) {
            const note = "changes results between builds";
            report.add(.float_mode, file.path, line_of(tree, token), note);
        }
        if (is_library) check_reserve(file, tree, token, report);
        check_silent_catch(file, tree, token, report);
        check_run_folder(file, tree, token, report);
        if (file.deterministic) check_ambient(file, tree, token, report);
    }
}

/// Zig writes a mark in all that an allocator gives and takes back, also in `safe`, and then an app
/// takes the memory of its limits and not the one that it uses. The tests want the marks.
fn check_reserve(file: File, tree: *const Ast, token: Ast.TokenIndex, report: *Report) void {
    const is_reserving = for ([_][]const u8{ "alloc", "alignedAlloc", "free" }) |name| {
        if (follows(tree, token, &.{ "allocator", ".", name, "(" })) break true;
    } else false;
    if (!is_reserving or std.mem.endsWith(u8, file.path, "_test.zig")) return;
    for ([_][]const u8{ "src/simulator/", "src/stdx/reserve.zig" }) |place| {
        if (std.mem.startsWith(u8, file.path, place)) return;
    }
    for (tree.rootDecls()) |node| {
        if (tree.nodeTag(node) != .test_decl) continue;
        if (token > tree.firstToken(node) and token < tree.lastToken(node)) return;
    }
    const note = "writes in all of it in a safe build; use `stdx.reserve` and `stdx.release`";
    report.add(.marked_reserve, file.path, line_of(tree, token), note);
}

fn check_ambient(file: File, tree: *const Ast, token: Ast.TokenIndex, report: *Report) void {
    const line = line_of(tree, token);
    for (ambient) |name| {
        if (!follows(tree, token, &.{ "std", ".", name })) continue;
        report.add(.ambient_nondeterminism, file.path, line, "must arrive through the event queue");
    }
    for ([_][]const u8{ "@intFromPtr", "@returnAddress", "threadlocal" }) |name| {
        if (!follows(tree, token, &.{name})) continue;
        report.add(.ambient_nondeterminism, file.path, line, "differs between two runs");
    }
}

/// A program of the build reads the folder that it is started in. Without a word about it that is
/// the one of whoever called `zig build`, which may be another copy of the repository.
fn check_run_folder(file: File, tree: *const Ast, token: Ast.TokenIndex, report: *Report) void {
    const runs = follows(tree, token, &.{ ".", "addRunArtifact", "(" }) or
        follows(tree, token, &.{ ".", "addSystemCommand", "(" });
    if (!runs) return;
    var end = token;
    while (end + 3 < tree.tokens.len and tree.tokenTag(end) != .semicolon) end += 1;
    if (follows(tree, end + 2, &.{ ".", "setCwd", "(" })) return;
    const note = "say in which folder it runs, with `setCwd` right after";
    report.add(.run_folder, file.path, line_of(tree, token), note);
}

/// An error dropped without a comment on its line or right above.
fn check_silent_catch(file: File, tree: *const Ast, token: Ast.TokenIndex, report: *Report) void {
    const dropped = follows(tree, token, &.{ "catch", "{", "}" }) or
        follows(tree, token, &.{ "catch", "|", "_", "|", "{", "}" }) or
        follows(tree, token, &.{ "else", "|", "_", "|", "{", "}" });
    if (!dropped) return;
    const start = tree.tokenStart(token);
    const line_start = if (std.mem.lastIndexOfScalar(u8, file.text[0..start], '\n')) |at|
        at + 1
    else
        0;
    const line_end = std.mem.indexOfScalarPos(u8, file.text, start, '\n') orelse file.text.len;
    if (std.mem.indexOf(u8, file.text[start..line_end], "//") != null) return;
    if (line_start > 0) {
        const before = file.text[0 .. line_start - 1];
        const above_start = if (std.mem.lastIndexOfScalar(u8, before, '\n')) |at| at + 1 else 0;
        const above = before[above_start..];
        if (std.mem.startsWith(u8, std.mem.trimStart(u8, above, " "), "//")) return;
    }
    const note = "say in a comment why the error does not matter";
    report.add(.silent_catch, file.path, line_of(tree, token), note);
}

fn check_field(file: File, tree: *const Ast, node: Ast.Node.Index, report: *Report) void {
    const field = tree.fullContainerField(node).?;
    const type_node = field.ast.type_expr.unwrap() orelse return;
    const token = tree.firstToken(type_node);
    if (token != tree.lastToken(type_node)) return;
    if (!std.mem.eql(u8, tree.tokenSlice(token), "usize")) return;
    const note = "its size depends on the target; use u32 or u64";
    report.add(.usize_field, file.path, line_of(tree, token), note);
}

fn check_function(file: File, tree: *const Ast, node: Ast.Node.Index, report: *Report) void {
    var buffer: [1]Ast.Node.Index = undefined;
    const prototype = tree.fullFnProto(&buffer, node).?;
    const name_token = prototype.name_token orelse return;
    const name = tree.tokenSlice(name_token);
    const line = line_of(tree, name_token);

    const return_type = prototype.ast.return_type.unwrap();
    const makes_type = if (return_type) |result|
        std.mem.eql(u8, tree.getNodeSource(result), "type")
    else
        false;
    if (makes_type != std.ascii.isUpper(name[0]) or (!makes_type and !is_snake_case(name))) {
        const note = "snake_case, or PascalCase when it returns a type";
        report.add(.function_name, file.path, line, note);
    }

    // A function that makes a type is a container: what counts is each function inside it.
    const lines = line_of(tree, tree.lastToken(node)) - line_of(tree, tree.firstToken(node)) + 1;
    if (!makes_type and lines > function_lines_max) {
        report.add(.function_length, file.path, line, "longer than 70 lines");
    }

    const body = tree.nodeData(node).node_and_node[1];
    const receiver = first_parameter(tree, name_token);
    for (tree.firstToken(body)..tree.lastToken(body)) |position| {
        const token: Ast.TokenIndex = @intCast(position);
        if (!follows(tree, token, &.{ name, "(" })) continue;
        if (tree.tokenTag(token - 1) == .keyword_fn) continue;
        if (tree.tokenTag(token - 1) == .period) {
            const owner = tree.tokenSlice(token - 2);
            if (tree.tokenTag(token - 3) == .period) continue;
            if (receiver == null or !std.mem.eql(u8, owner, receiver.?)) continue;
        }
        report.add(.recursion, file.path, line_of(tree, token), "calls itself; use a loop");
    }
}

fn first_parameter(tree: *const Ast, name_token: Ast.TokenIndex) ?[]const u8 {
    const token = name_token + 2;
    if (tree.tokenTag(token) != .identifier) return null;
    if (tree.tokenTag(token + 1) != .colon) return null;
    return tree.tokenSlice(token);
}

pub fn is_snake_case(name: []const u8) bool {
    for (name) |byte| {
        const good = std.ascii.isLower(byte) or std.ascii.isDigit(byte) or byte == '_';
        if (!good) return false;
    }
    return name.len > 0;
}

fn follows(tree: *const Ast, first: Ast.TokenIndex, texts: []const []const u8) bool {
    if (first + texts.len > tree.tokens.len) return false;
    for (texts, 0..) |text, offset| {
        const token: Ast.TokenIndex = first + @as(u32, @intCast(offset));
        if (!std.mem.eql(u8, tree.tokenSlice(token), text)) return false;
    }
    return true;
}

fn line_of(tree: *const Ast, token: Ast.TokenIndex) usize {
    return std.mem.count(u8, tree.source[0..tree.tokenStart(token)], "\n") + 1;
}
