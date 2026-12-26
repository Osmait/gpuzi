//! Uses an app as a person would, without a screen, for tests.

const std = @import("std");
const core = @import("core");
const platform = @import("platform");
const scene = @import("scene");
const stdx = @import("stdx");
const HeadlessApp = @import("headless_app.zig").HeadlessApp;
const Moment = platform.Moment;
const TreeOptions = @import("reading_text.zig").TreeOptions;
const Ui = @import("app_ui.zig").Ui;
const write_tree_of = @import("reading_text.zig").write_tree;

pub const Person = struct {
    gpa: std.mem.Allocator,
    ui: *Ui,
    app: HeadlessApp,
    now_ns: u64 = 0,

    /// What may end a run of the app.
    pub const RunError = @typeInfo(
        @typeInfo(@TypeOf(does)).@"fn".return_type.?,
    ).error_union.error_set;

    /// The interface must not move from here on.
    pub fn init(gpa: std.mem.Allocator, ui: *Ui) !Person {
        return .init_with(gpa, ui, .{});
    }

    /// In another window than the usual one, or in several.
    pub fn init_with(
        gpa: std.mem.Allocator,
        ui: *Ui,
        options: HeadlessApp.Options,
    ) !Person {
        var person: Person = .{ .gpa = gpa, .ui = ui, .app = try .init(gpa, options) };
        errdefer person.app.deinit(gpa);
        try person.does(&.{});
        return person;
    }

    pub fn deinit(person: *Person) void {
        person.app.deinit(person.gpa);
    }

    /// Each run is a window of its own, which has the focus only after `focus_gained`. Each input
    /// has a few empty moments after it: in one of them the app draws what changed.
    pub fn does(person: *Person, inputs: []const platform.Input) !void {
        const moments = try person.gpa.alloc(Moment, 5 * (inputs.len + 1));
        defer person.gpa.free(moments);
        var count: u32 = 0;
        for (0..inputs.len + 1) |index| {
            // With an empty one the app learns what time it is, before any timer.
            moments[count] = person.after(1, null);
            const input = if (index == 0) .focus_gained else inputs[index - 1];
            moments[count + 1] = person.after(1, input);
            for (2..5) |later| moments[count + later] = person.after(1, null);
            count += 5;
        }
        try person.app.run(person.ui.view(), moments[0..count]);
    }

    pub fn waits(person: *Person, milliseconds: u64) !void {
        const start = person.after(1, null);
        const end = person.after(milliseconds, null);
        const last = person.after(1, null);
        try person.app.run(person.ui.view(), &.{ start, end, last, person.after(1, null) });
    }

    /// Something that comes from outside of the window.
    pub fn hears(person: *Person, event: platform.Event) !void {
        const start = person.after(1, null);
        var moment = person.after(1, null);
        moment.event = event;
        const later = person.after(1, null);
        try person.app.run(person.ui.view(), &.{ start, moment, later, person.after(1, null) });
    }

    fn after(person: *Person, milliseconds: u64, input: ?platform.Input) Moment {
        person.now_ns += milliseconds * std.time.ns_per_ms;
        const event = input orelse return .{ .time_ns = person.now_ns };
        return .{ .time_ns = person.now_ns, .event = .{ .input = event } };
    }

    /// The button, the text or the row that says exactly this, in the middle of what is seen of it.
    /// `error.NotSeen` when it is not there, and when all of it is cut, scrolled away or covered.
    pub fn clicks(person: *Person, name: []const u8) !void {
        try person.clicks_with(.left, name);
    }

    pub fn clicks_with(person: *Person, button: platform.Button, name: []const u8) !void {
        const reading = person.ui.reading(.main) orelse return error.NotSeen;
        const named = reading.thing_named(name) orelse return error.NotSeen;
        const point = reading.click_point(named) orelse return error.NotSeen;
        try person.does(&.{
            .{ .pointer_entered = .{ .x = point[0], .y = point[1] } },
            .{ .button_pressed = button },
            .{ .button_released = button },
        });
    }

    pub fn clicks_at(person: *Person, x: f32, y: f32) !void {
        try person.does(&.{
            .{ .pointer_entered = .{ .x = x, .y = y } },
            .{ .button_pressed = .left },
            .{ .button_released = .left },
        });
    }

    pub fn presses(person: *Person, comptime stroke: []const u8) RunError!void {
        try person.does(&.{
            .{ .key_pressed = .{ .key = .any, .stroke = core.stroke(stroke) } },
            .{ .key_released = .any },
        });
    }

    pub fn writes(person: *Person, text: []const u8) !void {
        var letters: stdx.Letters = .{ .bytes = text };
        while (letters.next()) |letter| try person.does(&.{
            .{ .key_pressed = .{ .key = .any, .text = platform.KeyText.of(letter.bytes).? } },
            .{ .key_released = .any },
        });
    }

    pub fn sees(person: *Person, name: []const u8) bool {
        return person.find(name) != null;
    }

    /// What a screen reader finds in the window, as text: a line for each thing.
    pub fn write_tree(
        person: *Person,
        writer: *std.Io.Writer,
        options: TreeOptions,
    ) !void {
        const reading = person.ui.reading(.main) orelse return error.NotSeen;
        try write_tree_of(&reading, writer, options);
    }

    /// Where the first one with this name is, from the outside in, also when it is cut or scrolled
    /// away.
    pub fn find(person: *Person, name: []const u8) ?scene.Rect {
        const reading = person.ui.reading(.main) orelse return null;
        return reading.find(name);
    }
};
