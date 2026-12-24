//! Uses an app as a person would, without a screen, for tests. It is made with the public API
//! alone, so it can be copied into any project.

const std = @import("std");
const gpuzi = @import("gpuzi");

/// What a window hears, such as an input, or a line from another program.
const Event = std.meta.Child(@FieldType(gpuzi.testing.Moment, "event"));

pub const Person = struct {
    gpa: std.mem.Allocator,
    ui: *gpuzi.Ui,
    app: gpuzi.testing.HeadlessApp,
    now_ns: u64 = 0,

    /// The interface must not move from here on.
    pub fn init(gpa: std.mem.Allocator, ui: *gpuzi.Ui) !Person {
        return .init_with(gpa, ui, .{});
    }

    /// In another window than the usual one, or in several.
    pub fn init_with(
        gpa: std.mem.Allocator,
        ui: *gpuzi.Ui,
        options: gpuzi.testing.HeadlessApp.Options,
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
    pub fn does(person: *Person, inputs: []const gpuzi.testing.Input) !void {
        var moments: [256]gpuzi.testing.Moment = undefined;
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
    pub fn hears(person: *Person, event: Event) !void {
        const start = person.after(1, null);
        var moment = person.after(1, null);
        moment.event = event;
        const later = person.after(1, null);
        try person.app.run(person.ui.view(), &.{ start, moment, later, person.after(1, null) });
    }

    fn after(person: *Person, milliseconds: u64, input: ?gpuzi.testing.Input) gpuzi.testing.Moment {
        person.now_ns += milliseconds * std.time.ns_per_ms;
        const event = input orelse return .{ .time_ns = person.now_ns };
        return .{ .time_ns = person.now_ns, .event = .{ .input = event } };
    }

    /// The button, the text or the row that says exactly this.
    pub fn clicks(person: *Person, name: []const u8) !void {
        try person.clicks_with(.left, name);
    }

    pub fn clicks_with(person: *Person, button: gpuzi.testing.MouseButton, name: []const u8) !void {
        const place = person.find(name) orelse return error.NotSeen;
        try person.does(&.{
            .{ .pointer_entered = .{
                .x = place.x + place.width / 2,
                .y = place.y + place.height / 2,
            } },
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

    pub fn presses(person: *Person, comptime stroke: []const u8) !void {
        try person.does(&.{
            .{ .key_pressed = .{ .key = .any, .stroke = gpuzi.testing.stroke(stroke) } },
            .{ .key_released = .any },
        });
    }

    pub fn writes(person: *Person, text: []const u8) !void {
        for (text) |letter| try person.does(&.{
            .{ .key_pressed = .{ .key = .any, .text = gpuzi.testing.KeyText.of(&.{letter}).? } },
            .{ .key_released = .any },
        });
    }

    pub fn sees(person: *Person, name: []const u8) bool {
        return person.find(name) != null;
    }

    /// Goes through the window as a screen reader does, from the outside in.
    pub fn find(person: *Person, name: []const u8) ?gpuzi.Rect {
        const reading = person.ui.reading(.main) orelse return null;
        var waiting: [1_024]@TypeOf(reading.window()) = undefined;
        waiting[0] = reading.window();
        var count: u32 = 1;
        while (count > 0) {
            count -= 1;
            const thing = waiting[count];
            var room: [1_024]u8 = undefined;
            const said = reading.name(thing, &room);
            if (std.mem.eql(u8, said, name)) return reading.bounds(thing);
            var inside = reading.children(thing);
            while (inside.next()) |child| {
                waiting[count] = child;
                count += 1;
            }
        }
        return null;
    }
};
