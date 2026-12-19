//! S4: stores handlers, changes the code of the view, compiles it, loads it without closing, and uses the
//! handlers that were stored before.
//!
//! Usage: host ZIG SOURCE WORK, with the compiler, the directory of the view and one for its libraries.

const std = @import("std");
const contract = @import("contract");
const changes = @import("changes.zig");
const isolation = @import("isolation.zig");
const speed = @import("speed.zig");
const Change = changes.Change;
const State = changes.State;

/// A child that dies is one of the answers, so nobody should catch its signal.
pub const std_options: std.Options = .{ .enable_segfault_handler = false };

const Way = enum {
    /// Frees the old library and then loads the new one.
    pointer_close_open,
    /// Loads the new library and then frees the old one.
    pointer_open_close,
    /// Never frees a library.
    pointer_keep,
    index,
    name,
    /// The name with the type of its argument, and a library with another state is refused.
    name_checked,
};

/// What a node keeps. A real one needs only one of these fields.
const Stored = struct { call: contract.Call, index: u32, name: u64, signature: u64, argument: u64 };

const Loaded = struct {
    file: std.DynLib,
    library: contract.Library,

    fn open(path: []const u8) !Loaded {
        var file = try std.DynLib.open(path);
        errdefer file.close();
        const library = file.lookup(*const contract.Library, contract.symbol) orelse
            return error.NotALibraryOfViews;
        if (library.abi_version != contract.abi_version) return error.AnotherAbi;
        return .{ .file = file, .library = library.* };
    }

    fn store(loaded: *const Loaded, name: []const u8, argument: u64) !Stored {
        const wanted = std.hash.Fnv1a_64.hash(name);
        for (loaded.library.functions[0..loaded.library.function_count], 0..) |function, index| {
            if (function.name != wanted) continue;
            return .{
                .call = function.call,
                .index = @intCast(index),
                .name = function.name,
                .signature = function.signature,
                .argument = argument,
            };
        }
        return error.NoSuchFunction;
    }

    /// Null when the code has no such function.
    fn find(loaded: *const Loaded, way: Way, stored: Stored) ?contract.Call {
        const functions = loaded.library.functions[0..loaded.library.function_count];
        switch (way) {
            .pointer_close_open, .pointer_open_close, .pointer_keep => return stored.call,
            .index => return if (stored.index < functions.len) functions[stored.index].call else null,
            .name => for (functions) |function| {
                if (function.name == stored.name) return function.call;
            },
            .name_checked => for (functions) |function| {
                if (function.signature == stored.signature) return function.call;
            },
        }
        return null;
    }
};

const Outcome = enum { new_code, old_code, nothing_ran, something_else, crash };

fn classify(change: Change, state: State) Outcome {
    if (change.after_new) |after| if (std.meta.eql(state, after)) return .new_code;
    if (std.meta.eql(state, change.after_old)) return .old_code;
    if (std.meta.eql(state, changes.before)) return .nothing_ran;
    return .something_else;
}

fn is_right(change: Change, outcome: Outcome) bool {
    return switch (change.expected) {
        .new_code => outcome == .new_code,
        .dropped => outcome == .nothing_ran,
        .refused => outcome == .old_code,
    };
}

/// Frees `current` unless the way says not to, and returns what is in use afterwards.
fn reload(way: Way, current: *Loaded, path: ?[]const u8) !void {
    // Without a library there is nothing to load: every way keeps the old one.
    const new_path = path orelse return;
    if (way == .pointer_close_open) {
        current.file.close();
        current.* = try .open(new_path);
        return;
    }
    var new = try Loaded.open(new_path);
    if (way == .name_checked and new.library.state_layout != current.library.state_layout) {
        new.file.close();
        return;
    }
    if (way != .pointer_keep) current.file.close();
    current.* = new;
}

const Attempt = struct {
    way: Way,
    change: Change,
    old: *Loaded,
    stored: Stored,
    path: ?[]const u8,
    state: *align(8) State,

    fn run(attempt: Attempt) !void {
        try reload(attempt.way, attempt.old, attempt.path);
        const call = attempt.old.find(attempt.way, attempt.stored) orelse return;
        call(attempt.state, attempt.stored.argument);
    }
};

const Compiler = struct {
    arena: std.mem.Allocator,
    io: std.Io,
    zig: []const u8,
    source: []const u8,
    work: []const u8,
    count: u32 = 0,
    slowest_ms: i64 = 0,

    /// Null when the code does not compile. Each library gets a new name: loading a path that is already
    /// loaded gives back the old library.
    fn compile(compiler: *Compiler, edits: []const changes.Edit) !?[]const u8 {
        const cwd = std.Io.Dir.cwd();
        const arena = compiler.arena;
        const original = try std.fmt.allocPrint(arena, "{s}/view.zig", .{compiler.source});
        var text = try cwd.readFileAlloc(compiler.io, original, arena, .limited(1 << 20));
        for (edits) |edit| {
            if (std.mem.count(u8, text, edit.find) != 1) return error.EditDoesNotMatch;
            text = try std.mem.replaceOwned(u8, arena, text, edit.find, edit.replace);
        }
        const path = try std.fmt.allocPrint(arena, "{s}/view.zig", .{compiler.work});
        try cwd.writeFile(compiler.io, .{ .sub_path = path, .data = text });
        const library = try std.fmt.allocPrint(arena, "{s}/view-{d}.so", .{
            compiler.work, compiler.count,
        });
        compiler.count += 1;
        const start = std.Io.Clock.awake.now(compiler.io);
        const result = try std.process.run(arena, compiler.io, .{ .argv = &.{
            compiler.zig,
            "build-lib",
            "-dynamic",
            "-Odebug",
            try std.fmt.allocPrint(arena, "-femit-bin={s}", .{library}),
            "--dep",
            "contract",
            try std.fmt.allocPrint(arena, "-Mroot={s}", .{path}),
            try std.fmt.allocPrint(arena, "-Mcontract={s}/contract.zig", .{compiler.source}),
        } });
        const elapsed = start.durationTo(std.Io.Clock.awake.now(compiler.io)).toMilliseconds();
        compiler.slowest_ms = @max(compiler.slowest_ms, elapsed);
        if (result.term == .exited and result.term.exited == 0) return library;
        if (std.mem.indexOf(u8, result.stderr, "error: expected expression") != null) return null;
        std.debug.print("{s}\n", .{result.stderr});
        return error.CompilerFailed;
    }
};

pub fn main(init: std.process.Init) !void {
    const arena = init.arena.allocator();
    const arguments = try init.minimal.args.toSlice(arena);
    if (arguments.len != 4) return error.WrongArguments;
    try std.Io.Dir.cwd().createDirPath(init.io, arguments[3]);
    var compiler: Compiler = .{
        .arena = arena,
        .io = init.io,
        .zig = arguments[1],
        .source = arguments[2],
        .work = arguments[3],
    };
    const original = (try compiler.compile(&.{})).?;
    var paths: [changes.changes.len]?[]const u8 = undefined;
    var old = try Loaded.open(original);

    var passed: std.EnumArray(Way, bool) = .initFill(true);
    std.debug.print("| Change | ", .{});
    for (std.enums.values(Way)) |way| std.debug.print("`{t}` | ", .{way});
    std.debug.print("\n", .{});
    for (changes.changes, &paths) |change, *path| {
        path.* = try compiler.compile(change.edits);
        std.debug.print("| {s} | ", .{change.name});
        for (std.enums.values(Way)) |way| {
            var state: State = undefined;
            const outcome = try attempt_apart(way, change, &old, path.*, &state);
            const right = is_right(change, outcome);
            if (!right and !change.undetectable) passed.set(way, false);
            std.debug.print("{t}", .{outcome});
            // To tell which wrong thing happened.
            if (outcome == .something_else) std.debug.print(" {any}", .{state[0..3]});
            std.debug.print("{s} | ", .{if (right) "" else " (wrong)"});
        }
        std.debug.print("\n", .{});
    }

    std.debug.print("\nrules 1 to 4: ", .{});
    for (std.enums.values(Way)) |way| {
        std.debug.print("{t} {s}; ", .{ way, if (passed.get(way)) "PASSES" else "fails" });
    }
    std.debug.print("\n", .{});
    try show_same_place(&old, original, paths[0].?);
    const soaked = try soak(arena, init.io, compiler.work, &old, original, &paths);
    try show_same_path(arena, init.io, compiler.work, original, paths[0].?);
    const cheap = speed.measure(init.io);
    std.debug.print("slowest compilation: {d} ms\n", .{compiler.slowest_ms});
    const accepted = passed.get(.name_checked) and soaked and cheap;
    std.debug.print("\nverdict: {s}\n", .{if (accepted) "name_checked passes S4" else "S4 fails"});
    if (!accepted) return error.ExperimentFailed;
}

/// In a child process, because some ways crash.
fn attempt_apart(way: Way, change: Change, old: *Loaded, path: ?[]const u8, after: *State) !Outcome {
    const state = try isolation.create_shared(State);
    state.* = changes.before;
    const attempt: Attempt = .{
        .way = way,
        .change = change,
        .old = old,
        .stored = try old.store(change.function, change.argument),
        .path = path,
        .state = state,
    };
    defer after.* = state.*;
    return switch (try isolation.run_apart(attempt, Attempt.run)) {
        .ended => classify(change, state.*),
        .failed => error.AttemptFailed,
        .killed => .crash,
    };
}

const rounds = 5;

/// Rule 5: every change in turn, going back to the original after each one, in this very process.
fn soak(
    arena: std.mem.Allocator,
    io: std.Io,
    work: []const u8,
    loaded: *Loaded,
    original: []const u8,
    paths: []const ?[]const u8,
) !bool {
    const way: Way = .name_checked;
    var reloads: u32 = 0;
    var wrong: u32 = 0;
    for (0..rounds) |_| for (changes.changes, paths) |change, path| {
        const stored = try loaded.store(change.function, change.argument);
        for ([_]?[]const u8{ path, original }) |next| {
            try reload(way, loaded, next);
            reloads += @intFromBool(next != null);
            var state: State align(8) = changes.before;
            if (loaded.find(way, stored)) |call| call(&state, stored.argument);
            const outcome = classify(change, state);
            const is_original = next != null and next.?.ptr == original.ptr;
            const right = if (is_original) outcome == .old_code else is_right(change, outcome);
            if (!right and !change.undetectable) wrong += 1;
        }
    };
    const mapped = try count_mapped(arena, io, work);
    std.debug.print("rule 5: {d} reloads, {d} wrong, {d} library in memory at the end\n", .{
        reloads, wrong, mapped,
    });
    // The count proves nothing unless it grows when nobody frees. The original is already in memory.
    var expected: u32 = 1;
    for (paths) |path| {
        _ = try Loaded.open(path orelse continue);
        expected += 1;
    }
    const kept = try count_mapped(arena, io, work);
    std.debug.print("        {d} in memory after loading every version and freeing none\n", .{kept});
    return reloads >= 20 and wrong == 0 and mapped == 1 and kept == expected;
}

/// Why an address may look right after freeing the old library: the new one can land in its place.
fn show_same_place(loaded: *Loaded, original: []const u8, changed: []const u8) !void {
    const before = try loaded.store("increment", 0);
    loaded.file.close();
    loaded.* = try .open(changed);
    const after = try loaded.store("increment", 0);
    std.debug.print("new library after freeing the old one: {s} address for the function\n", .{
        if (before.call == after.call) "the same" else "another",
    });
    loaded.file.close();
    loaded.* = try .open(original);
}

/// Why every compilation gets its own file name.
fn show_same_path(
    arena: std.mem.Allocator,
    io: std.Io,
    work: []const u8,
    original: []const u8,
    changed: []const u8,
) !void {
    const cwd = std.Io.Dir.cwd();
    const path = try std.fmt.allocPrint(arena, "{s}/same.so", .{work});
    const next = try std.fmt.allocPrint(arena, "{s}/same.so.next", .{work});
    try cwd.copyFile(original, cwd, path, io, .{});
    const first = try Loaded.open(path);
    // Renamed and not written in place, because the first one is still mapped.
    try cwd.copyFile(changed, cwd, next, io, .{});
    try cwd.rename(next, cwd, path, io);
    const second = try Loaded.open(path);
    const is_same = first.library.functions == second.library.functions;
    std.debug.print("same path while loaded: gives the {s} library\n", .{
        if (is_same) "old" else "new",
    });
}

fn count_mapped(arena: std.mem.Allocator, io: std.Io, work: []const u8) !u32 {
    const cwd = std.Io.Dir.cwd();
    var file = try cwd.openFile(io, "/proc/self/maps", .{});
    defer file.close(io);
    var buffer: [4096]u8 = undefined;
    // Files in /proc say that they have no bytes, so reading by size gives nothing.
    var reader = file.readerStreaming(io, &buffer);
    const text = try reader.interface.allocRemaining(arena, .limited(1 << 20));
    var names: std.StringHashMapUnmanaged(void) = .empty;
    var lines = std.mem.tokenizeScalar(u8, text, '\n');
    while (lines.next()) |line| {
        const start = std.mem.indexOf(u8, line, work) orelse continue;
        try names.put(arena, line[start..], {});
    }
    return names.count();
}
