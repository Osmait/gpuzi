//! Loads other code while an app is open (X3): it goes on with its state, and code that cannot go
//! on with it is refused. Each library is one of the versions of `counted.zig`.
//!
//! reload SECOND THIRD OTHER_STATE OTHER_BEHIND NEW_TYPE [--ledger FILE]

const std = @import("std");
const gpuzi = @import("gpuzi");
const ledger = @import("ledger");
const counted = @import("counted");
const files = @import("test_fonts");
const Counted = counted.Counted;

const Case = struct {
    ui: gpuzi.Ui,
    app: gpuzi.testing.HeadlessApp,
    root: gpuzi.Entity(Counted),
    now_ns: u64 = 0,

    fn click(case: *Case) !void {
        try case.hear(&.{
            .{ .pointer_entered = .{ .x = 10, .y = 10 } },
            .{ .button_pressed = .left },
            .{ .button_released = .left },
        });
    }

    fn press(case: *Case, comptime name: []const u8) !void {
        const key: gpuzi.testing.Key = @fromBackingInt(30);
        try case.hear(&.{
            .focus_gained,
            .{ .key_pressed = .{ .key = key, .stroke = gpuzi.testing.stroke(name) } },
            .{ .key_released = key },
        });
    }

    fn hear(case: *Case, inputs: *const [3]gpuzi.testing.Input) !void {
        var moments: [inputs.len + 1]gpuzi.testing.Moment = undefined;
        for (inputs, moments[0..inputs.len]) |input, *moment| {
            case.now_ns += std.time.ns_per_s;
            moment.* = .{ .time_ns = case.now_ns, .event = .{ .input = input } };
        }
        moments[inputs.len] = .{ .time_ns = case.now_ns + 1 };
        try case.app.run(case.ui.view(), &moments);
    }

    /// As when the compiler wrote the file.
    fn load(case: *Case, path: []const u8, wanted: anytype) !void {
        const reload = &case.ui.inner.reload.?;
        reload.path = path;
        reload.load(&case.ui.inner.store);
        if (reload.last != wanted) {
            std.debug.print("reload: {s}: {t}, and not {t}\n", .{
                path, reload.last, @as(@TypeOf(reload.last), wanted),
            });
            return error.CheckFailed;
        }
        case.now_ns += 1;
        try case.app.run(case.ui.view(), &.{.{ .time_ns = case.now_ns }});
    }

    fn count(case: *const Case) u32 {
        return case.ui.read(case.root).?.state.count;
    }

    fn width(case: *Case) !f32 {
        const id: gpuzi.ElementId = .{ .view = case.root.view(), .key = counted.key };
        return (case.ui.inner.frame_of(.main).bounds(id) orelse return error.NotShown).width;
    }
};

fn expect(is_true: bool, comptime what: []const u8) !void {
    if (is_true) return;
    std.debug.print("reload: not so: {s}\n", .{what});
    return error.CheckFailed;
}

fn check(gpa: std.mem.Allocator, paths: []const []const u8) !void {
    var behind: Counted.Behind = .{};
    var ui: gpuzi.Ui = try .init(gpa, .{
        .entities = counted.entities,
        .fonts = null,
        .sources = .{ .is_scripted = true },
        .reload = .{ .path = "" },
    });
    const root = ui.create(Counted, .{ .data = .{ .behind = &behind } }) catch unreachable;
    ui.show(root);
    var case: Case = .{
        .ui = ui,
        .app = try .init(gpa, .{ .size = .{ .width = 200, .height = 200 } }),
        .root = root,
    };
    defer case.ui.deinit(gpa);
    defer case.app.deinit(gpa);
    try case.click();
    try case.click();
    try expect(case.count() == 2 and try case.width() == 40, "the first code runs");
    const gone = root.on(.gone);

    // The library that is not one, before any other.
    try case.load("build.zig", .not_loaded);
    try case.load("there/is/nothing.so", .not_loaded);
    try cut_libraries(gpa, &case, paths[0]);
    try case.load(paths[0], .loaded);
    try expect(case.count() == 2, "the state stays");
    try expect(try case.width() == 80, "every view is described by the new code");
    try case.click();
    try expect(case.count() == 12, "a click runs the new code");
    try expect(behind.total == 12, "and what is behind a pointer is the same one");
    const result = case.ui.inner.store.dispatch(gone);
    try expect(result == .function_unknown, "a function that is gone does not run");
    try expect(case.count() == 12, "nor another one in its place");

    // Refused, and the code that ran goes on.
    for ([_]usize{ 2, 3 }) |index| try case.load(paths[index], .other_shape);
    try case.load(paths[4], .new_type);
    try case.click();
    try expect(case.count() == 22, "after refusing, the last code goes on");
    // The same source again and again. Each one is another copy.
    for (0..8) |index| try case.load(paths[index % 2], .loaded);
    try case.click();
    try expect(case.count() == 32, "and after many of them too");
    try expect(case.ui.inner.reload.?.count == 9, "each one was counted");
}

/// As a copy that somebody stopped, or a disk that is full.
fn cut_libraries(gpa: std.mem.Allocator, case: *Case, path: []const u8) !void {
    const io = std.Options.debug_io;
    const cwd = std.Io.Dir.cwd();
    const whole = try cwd.readFileAlloc(io, path, gpa, .limited(64 << 20));
    defer gpa.free(whole);
    const cut = try std.fmt.allocPrint(gpa, "{s}.cut", .{path});
    defer gpa.free(cut);
    // It is in the cache of the compiler, where one more file is no harm.
    defer cwd.deleteFile(io, cut) catch {};
    // The linker leaves some room after the last thing, and without it nothing is lost.
    for ([_]u64{ 0, 10, 63, 64, 100, 500, 700, 900 }) |part| {
        const size = if (part < 100) part else whole.len * part / 1_000;
        try cwd.writeFile(io, .{ .sub_path = cut, .data = whole[0..size] });
        try case.load(cut, .not_loaded);
    }
}

/// What closes phase 11 (G11.1): a failure is found, the app goes back to before it, the code that
/// is right takes its place, and the app goes on.
fn fix_a_failure(gpa: std.mem.Allocator, fixed: []const u8) !void {
    var behind: Counted.Behind = .{};
    var ui: gpuzi.Ui = try .init(gpa, .{
        .entities = counted.entities,
        .fonts = .{ .families = &.{.{ .name = "sans", .bytes = files.latin }} },
        .sources = .{ .is_scripted = true },
        .reload = .{ .path = "" },
        .inspector = .{},
    });
    const root = ui.create(Counted, .{ .data = .{ .behind = &behind } }) catch unreachable;
    ui.show(root);
    var case: Case = .{
        .ui = ui,
        .app = try .init(gpa, .{ .size = .{ .width = 600, .height = 400 } }),
        .root = root,
    };
    defer case.ui.deinit(gpa);
    defer case.app.deinit(gpa);
    try case.press("tab");
    try case.click();
    try case.click();
    // It should have been eleven.
    try expect(case.count() == 2, "the failure is there");
    try case.press("ctrl+shift+i");
    try case.press("t");
    try case.press("left");
    try expect(case.count() == 1, "before the click that failed");
    // Also while somebody looks at another moment.
    try case.load(fixed, .loaded);
    try expect(case.count() == 1, "the new code is at the same moment");
    try case.press("enter");
    try case.click();
    try expect(case.count() == 11, "the same click is right, and what was before it is there");
}

pub fn main(init: std.process.Init) !void {
    const words = try init.minimal.args.toSlice(init.arena.allocator());
    if (words.len != 6 and words.len != 8) return error.WrongArguments;
    var paths: [5][]const u8 = undefined;
    for (&paths, words[1..6]) |*path, word| path.* = word;
    try check(init.gpa, &paths);
    std.debug.print("reload: other code goes on with the state, or is refused\n", .{});
    try fix_a_failure(init.gpa, paths[0]);
    std.debug.print("reload: a failure was fixed without losing the session\n", .{});
    if (words.len == 8) try ledger.write(init.io, words[7], &.{
        "reload.keeps_its_state",
        "reload.refuses_another_layout",
        "reload.fixes_a_failure_in_the_same_session",
    });
}
