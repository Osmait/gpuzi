//! comments [BASE]. Looks for a new declaration that took the comment of the next one, which
//! happens when something is written between a comment and what it explains. Nothing in one version
//! of a file shows it, so this compares each file with what it was in BASE: the common ancestor
//! with `origin/main`, or else the commit before. Without `git` or without a commit before, there
//! is nothing to compare and it says so.

const std = @import("std");
const Ast = std.zig.Ast;

const output_size_max = 16 << 20;
const file_size_max = 4 << 20;

pub fn main(init: std.process.Init) !void {
    const arena = init.arena.allocator();
    const arguments = try init.minimal.args.toSlice(arena);
    if (arguments.len > 2) return error.WrongArguments;
    const base = if (arguments.len == 2) arguments[1] else try find_base(arena, init.io) orelse {
        return std.debug.print("comments: there is no other version to compare with\n", .{});
    };
    const listed = try git(arena, init.io, &.{
        "diff", "--name-only", "--diff-filter=M", base, "--", "*.zig",
    }) orelse return error.NoSuchBase;
    var problem_count: u32 = 0;
    var paths = std.mem.tokenizeScalar(u8, listed, '\n');
    while (paths.next()) |path| {
        const name = try std.fmt.allocPrint(arena, "{s}:{s}", .{ base, path });
        const before = try git(arena, init.io, &.{ "show", name }) orelse return error.NoSuchFile;
        const cwd = std.Io.Dir.cwd();
        const now = try cwd.readFileAlloc(init.io, path, arena, .limited(file_size_max));
        for (try moved(arena, before, now)) |each| {
            problem_count += 1;
            std.debug.print(
                "{s}: the comment \"{s}\" was of `{s}` and is over `{s}` now\n",
                .{ path, each.line, each.owner, each.taker },
            );
        }
    }
    if (problem_count > 0) return error.CommentMoved;
}

fn find_base(arena: std.mem.Allocator, io: std.Io) !?[]const u8 {
    const shared = try git(arena, io, &.{ "merge-base", "HEAD", "origin/main" });
    const head = try git(arena, io, &.{ "rev-parse", "HEAD" });
    if (shared) |some| if (head) |last| if (!std.mem.eql(u8, some, last)) return trim(some);
    const before = try git(arena, io, &.{ "rev-parse", "--verify", "--quiet", "HEAD~1" });
    return if (before) |some| trim(some) else null;
}

fn trim(text: []const u8) []const u8 {
    return std.mem.trim(u8, text, " \n");
}

/// What it says, or null when it fails or is not there.
fn git(arena: std.mem.Allocator, io: std.Io, words: []const []const u8) !?[]const u8 {
    const all = try std.mem.concat(arena, []const u8, &.{ &.{"git"}, words });
    const result = std.process.run(arena, io, .{
        .argv = all,
        .stdout_limit = .limited(output_size_max),
    }) catch |failure| switch (failure) {
        error.FileNotFound => return null,
        else => return failure,
    };
    return if (result.term == .exited and result.term.exited == 0) result.stdout else null;
}

const Moved = struct { line: []const u8, owner: []const u8, taker: []const u8 };

/// The comments that left what they were over, which has none now, for something else that is new.
fn moved(arena: std.mem.Allocator, before: []const u8, now: []const u8) ![]const Moved {
    const old = try comments(arena, before);
    const new = try comments(arena, now);
    var found: std.ArrayList(Moved) = .empty;
    for (old.keys(), old.values()) |owner, line| {
        if (line.len == 0) continue;
        const left = new.get(owner) orelse continue;
        if (left.len > 0) continue;
        for (new.keys(), new.values()) |taker, taken| {
            if (!std.mem.eql(u8, line, taken) or old.contains(taker)) continue;
            try found.append(arena, .{ .line = line, .owner = owner, .taker = taker });
        }
    }
    return found.items;
}

/// The first line over each declaration and each field, by its name with those around it. Empty
/// without a comment. A name that is there twice, as in two tests, keeps the first one.
fn comments(
    arena: std.mem.Allocator,
    text: []const u8,
) !std.array_hash_map.String([]const u8) {
    const tree = try Ast.parse(arena, try arena.dupeSentinel(u8, text, 0), .{});
    if (tree.errors.len > 0) return error.SourceDoesNotParse;
    var declared: std.ArrayList(Declared) = .empty;
    for (0..tree.nodes.len) |position| {
        const node: Ast.Node.Index = @fromBackingInt(@as(u32, @intCast(position)));
        const main_token = tree.nodeMainToken(node);
        const name_token = switch (tree.nodeTag(node)) {
            .fn_decl => main_token + 1,
            .global_var_decl, .local_var_decl => main_token + 1,
            .simple_var_decl, .aligned_var_decl => main_token + 1,
            .container_field, .container_field_init, .container_field_align => main_token,
            else => continue,
        };
        const first = tree.firstToken(node);
        try declared.append(arena, .{
            .name = tree.tokenSlice(name_token),
            .line = comment_over(&tree, first),
            .first = first,
            .last = tree.lastToken(node),
        });
    }
    std.mem.sort(Declared, declared.items, {}, Declared.is_before);

    var found: std.array_hash_map.String([]const u8) = .empty;
    for (declared.items, 0..) |each, index| {
        const full = try full_name(arena, declared.items[0..index], each);
        const entry = try found.getOrPut(arena, full);
        if (!entry.found_existing) entry.value_ptr.* = each.line;
    }
    return found;
}

const Declared = struct {
    name: []const u8,
    /// Empty without a comment.
    line: []const u8,
    first: Ast.TokenIndex,
    last: Ast.TokenIndex,

    fn is_before(_: void, left: Declared, right: Declared) bool {
        return left.first < right.first;
    }
};

/// With the names of what it is inside of: a file has many functions called `init`.
fn full_name(arena: std.mem.Allocator, before: []const Declared, one: Declared) ![]const u8 {
    var name: std.Io.Writer.Allocating = .init(arena);
    for (before) |outer| {
        if (outer.last >= one.last) try name.writer.print("{s}.", .{outer.name});
    }
    try name.writer.writeAll(one.name);
    return name.written();
}

fn comment_over(tree: *const Ast, first: Ast.TokenIndex) []const u8 {
    var token = first;
    while (token > 0 and tree.tokenTag(token - 1) == .doc_comment) token -= 1;
    return if (token == first) "" else tree.tokenSlice(token);
}

test "comments: one that stays over something new is found, and one that moves with it is not" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const before =
        \\const Shape = struct {
        \\    /// How wide.
        \\    width: u32,
        \\
        \\    /// Makes it larger.
        \\    /// By one.
        \\    pub fn grow(shape: *Shape) void {
        \\        shape.width += 1;
        \\    }
        \\};
        \\fn grow() void {}
        \\
    ;
    const taken =
        \\const Shape = struct {
        \\    /// How wide.
        \\    height: u32,
        \\    width: u32,
        \\
        \\    /// Makes it larger.
        \\    /// By one.
        \\    fn shrink() void {}
        \\
        \\    pub fn grow(shape: *Shape) void {
        \\        shape.width += 1;
        \\    }
        \\};
        \\fn grow() void {}
        \\
    ;
    const found = try moved(arena.allocator(), before, taken);
    try std.testing.expectEqual(2, found.len);
    try std.testing.expectEqualStrings("Shape.width", found[0].owner);
    try std.testing.expectEqualStrings("Shape.height", found[0].taker);
    try std.testing.expectEqualStrings("Shape.grow", found[1].owner);
    try std.testing.expectEqualStrings("Shape.shrink", found[1].taker);
    try std.testing.expectEqualStrings("/// Makes it larger.", found[1].line);

    const right =
        \\const Shape = struct {
        \\    height: u32,
        \\    /// How wide.
        \\    width: u32,
        \\    /// Makes it larger.
        \\    pub fn increase(shape: *Shape) void {
        \\        shape.width += 1;
        \\    }
        \\};
        \\fn grow() void {}
        \\
    ;
    try std.testing.expectEqual(0, (try moved(arena.allocator(), before, right)).len);
    try std.testing.expectEqual(0, (try moved(arena.allocator(), before, before)).len);
}
