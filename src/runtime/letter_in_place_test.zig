//! What a person writes is in the field where they were writing, however they go to another one
//! while the first key of a shortcut of two still waits (ADR 0109).

const std = @import("std");
const core = @import("core");
const elements = @import("elements");
const files = @import("test_fonts");
const platform = @import("platform");
const stdx = @import("stdx");
const HeadlessApp = @import("headless_app.zig").HeadlessApp;
const TextField = elements.TextField;
const Ui = @import("ui.zig").Ui;
const key = @import("field_test.zig").key;

const Action = enum { comment };
const names = [2][]const u8{ "First", "Second" };

/// Two fields of 20 points, one over the other.
const Page = struct {
    state: struct { fields: [2]core.Entity(TextField), ran: u32 = 0 },

    pub fn act(page: *Page, _: *core.Context(Page), _: Action) void {
        page.state.ran += 1;
    }

    pub fn describe(page: *const Page, context: *const core.Context(Page), b: *core.Builder) !void {
        try b.open(.{ .keys = &.{ .answers = context.answers(Action, &.{.comment}, .act) } });
        for (page.state.fields) |field| try b.leaf(.{ .view = field.view() });
        b.close();
    }
};

const Case = struct {
    ui: Ui,
    app: HeadlessApp,
    fields: [2]core.Entity(TextField),
    time_ns: u64 = std.time.ns_per_s,
    /// All that happens is in one script, because each one is another window.
    script: [128]platform.Moment = undefined,
    count: u32 = 0,

    fn init() !Case {
        const allocator = std.testing.allocator;
        var ui: Ui = try .init(allocator, .{
            .entities = &.{ .of(Page, 1), .of(TextField, 2) },
            .limits = .{ .nodes = 16, .text_size = 256, .glyphs = 256, .keys = 8 },
            .fonts = .{ .families = &.{.{ .name = "sans", .bytes = files.latin }} },
            .shortcuts = core.shortcuts(Action, .{.{ "g c", .comment }}),
        });
        errdefer ui.deinit(allocator);
        var fields: [2]core.Entity(TextField) = undefined;
        for (&fields, names) |*field, name| {
            field.* = try ui.store.create(TextField, try .init(allocator, .{
                .bytes_max = 32,
                .name = name,
                .text = .{ .size = 20, .line_height = 1 },
                .box = .{},
            }));
        }
        ui.show(try ui.store.create(Page, .{ .state = .{ .fields = fields } }));
        ui.store.ask_focus(fields[0], TextField.key);
        const size: platform.Size = .{ .width = 1_600, .height = 40 };
        const app: HeadlessApp = try .init(allocator, .{ .size = size });
        var case: Case = .{ .ui = ui, .app = app, .fields = fields };
        case.hear(&.{.{ .input = .focus_gained }}, 10);
        return case;
    }

    fn deinit(case: *Case) void {
        case.app.deinit(std.testing.allocator);
        case.ui.deinit(std.testing.allocator);
    }

    /// One thing after the other, and then `wait_ms` go by.
    fn hear(case: *Case, events: []const platform.Event, wait_ms: u32) void {
        for (events) |event| {
            case.time_ns += std.time.ns_per_ms;
            case.script[case.count] = .{ .time_ns = case.time_ns, .event = event };
            case.count += 1;
        }
        case.time_ns += wait_ms * std.time.ns_per_ms;
        case.script[case.count] = .{ .time_ns = case.time_ns };
        case.count += 1;
    }

    fn run(case: *Case) !void {
        try case.app.run(case.ui.view(), case.script[0..case.count]);
        case.count = 0;
        case.hear(&.{.{ .input = .focus_gained }}, 10);
    }

    const Way = enum { mouse, finger, screen_reader, tab };

    fn go_to(case: *Case, wanted: u32, way: Way, wait_ms: u32) void {
        // After the last letter that it may have, and never twice in one place, which would select.
        const x: f32 = @floatFromInt(400 + case.count);
        const point: platform.Point = .{ .x = x * 3, .y = if (wanted == 0) 10 else 30 };
        switch (way) {
            .mouse => case.hear(&.{
                .{ .input = .{ .pointer_entered = point } },
                .{ .input = .{ .button_pressed = .left } },
                .{ .input = .{ .button_released = .left } },
            }, wait_ms),
            .finger => case.hear(&.{
                .{ .input = .{ .finger_pressed = point } },
                .{ .input = .finger_released },
            }, wait_ms),
            // Nothing of the field may have changed since the last run.
            .screen_reader => {
                const thing = case.ui.read(.main).?.thing_named(names[wanted]).?;
                case.hear(&.{.{ .asked = .{
                    .window = .main,
                    .what = .focus,
                    .node = thing.node,
                    .made = thing.made,
                } }}, wait_ms);
            },
            .tab => {
                const tab = if (wanted == 0) key("shift+tab") else key("tab");
                case.hear(&.{
                    .{ .input = tab },
                    .{ .input = .{ .key_released = tab.key_pressed.key } },
                }, wait_ms);
            },
        }
    }

    fn write(case: *Case, comptime letter: []const u8, wait_ms: u32) void {
        var press = key(letter);
        press.key_pressed.text = platform.KeyText.of(letter).?;
        case.hear(&.{
            .{ .input = press },
            .{ .input = .{ .key_released = press.key_pressed.key } },
        }, wait_ms);
    }

    fn expect(case: *const Case, first: []const u8, second: []const u8) !void {
        for (case.fields, [2][]const u8{ first, second }) |field, wanted| {
            try std.testing.expectEqualStrings(wanted, case.ui.store.read(field).?.text());
        }
    }
};

test "chords: a letter that waits is written before a person goes to another field" {
    for (std.enums.values(Case.Way)) |way| {
        errdefer std.debug.print("with {t}\n", .{way});
        var case: Case = try .init();
        defer case.deinit();
        try case.run();
        case.write("g", 100);
        case.go_to(1, way, 2_000);
        case.write("x", 100);
        try case.run();
        try case.expect("g", "x");
    }
}

/// Writes and goes from one field to the other, with less and more time than a key waits.
fn write_in_both(prng: *stdx.Prng) !void {
    var case: Case = try .init();
    defer case.deinit();
    var wanted: [2][20]u8 = undefined;
    var sizes: [2]u32 = @splat(0);
    var at: u32 = 0;
    const ways = [_]Case.Way{ .mouse, .finger, .tab };
    for (0..20) |_| {
        const wait_ms = prng.between(20, 1_500);
        if (prng.chance(40)) {
            at = 1 - at;
            case.go_to(at, ways[prng.below(ways.len)], wait_ms);
            continue;
        }
        const waits = prng.chance(60);
        if (waits) case.write("g", wait_ms) else case.write("x", wait_ms);
        wanted[at][sizes[at]] = if (waits) 'g' else 'x';
        sizes[at] += 1;
    }
    case.hear(&.{}, 1_500);
    try case.run();
    try case.expect(wanted[0][0..sizes[0]], wanted[1][0..sizes[1]]);
}

test "chords: every letter is in the field where it was written, however a person goes around" {
    for (0..60) |seed| {
        var prng: stdx.Prng = .init(seed);
        errdefer std.debug.print("the seed is {d}\n", .{seed});
        try write_in_both(&prng);
    }
}
