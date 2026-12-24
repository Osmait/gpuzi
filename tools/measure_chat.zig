//! How long the chat of phase 10 takes, without a screen, with the load of its budget: 100,000
//! messages of one to thirty lines, no two alike, a chart of 4,096 points and twenty photos.
//!
//! measure_chat

const std = @import("std");
const chat = @import("chat");
const runtime = @import("runtime");
const Desk = @import("desk.zig").Desk;

const message_count = 100_000;
const sentence = "{d:0>6} goes on for some words more than what fits in one line, or does not. ";
const sentence_size = std.fmt.count(sentence, .{0});
const sentences_max = 30;

/// One after another, each one with its number. A message is some of them from its own number on,
/// so no two start alike, as those of people do not, and all of them are 8 MB and not 100.
fn create_words(arena: std.mem.Allocator) ![]const u8 {
    const words = try arena.alloc(u8, (message_count + sentences_max) * sentence_size);
    for (0..message_count + sentences_max) |number| {
        const room = words[number * sentence_size ..][0..sentence_size];
        _ = std.fmt.bufPrint(room, sentence, .{number}) catch unreachable;
    }
    return words;
}

fn create_messages(
    arena: std.mem.Allocator,
    room: chat.Room,
    words: []const u8,
) ![]chat.Message {
    const all = try arena.alloc(chat.Message, message_count);
    for (all, 0..) |*message, index| {
        // The last ones have the chart and the photos, one every five.
        const from_end = message_count - index;
        const special = from_end <= 5 * (room.images_max + 1) and from_end % 5 == 0;
        const size = ((index * 7) % sentences_max + 1) * sentence_size;
        message.* = .{
            .is_mine = index % 3 == 0,
            .what = if (!special)
                .{ .words = words[index * sentence_size ..][0..size] }
            else if (from_end == 5)
                .chart
            else
                .{ .photo = @intCast(from_end / 5 - 2) },
        };
    }
    return all;
}

pub fn main(init: std.process.Init) !void {
    const arena = init.arena.allocator();
    const room: chat.Room = .{
        .older_max = 0,
        .newer_max = message_count + 1_000,
        .images_max = 20,
        .pixels_bytes_max = 64 << 20,
    };
    const chart = try arena.alloc(f32, 4_096);
    for (chart, 0..) |*value, x| {
        value.* = 0.5 + 0.4 * @sin(@as(f32, @floatFromInt(x)) / 300);
    }
    var ui: runtime.Ui = try .init(init.gpa, chat.options(room));
    defer ui.deinit(init.gpa);
    const words = try create_words(arena);
    const root = try chat.create_chat(&ui, init.gpa, room, .{
        .messages = try create_messages(arena, room, words),
        .chart = chart,
    });
    ui.show(root);
    var desk: Desk = try .init(init.gpa, &ui, .{ .width = 1_280, .height = 800 });
    defer desk.app.deinit(init.gpa);
    _ = try desk.measure(.focus_gained);
    _ = try desk.measure(.{ .pointer_entered = .{ .x = 500, .y = 300 } });
    const drawn = ui.inner.drawings.drawn_count;
    // Up through the chart and the photos, a step of the wheel each time.
    for (desk.samples[0..300]) |*sample| {
        sample.* = try desk.measure(.{ .scrolled = .{ .x = 0, .y = -40 } });
    }
    desk.report("wheel up, through photos", 300);
    for (desk.samples[0..300]) |*sample| {
        sample.* = try desk.measure(.{ .scrolled = .{ .x = 0, .y = 40 } });
    }
    desk.report("wheel down, seen before", 300);
    const again = ui.inner.drawings.drawn_count - drawn;
    std.debug.print("shapes of the chart worked out again: {d}\n", .{again});
    // Its last message grows, as when somebody is writing it.
    for (desk.samples[0..200], 0..) |*sample, index| {
        const talk = ui.read(root).?.data.talk;
        const last = &talk.all[talk.end - 1];
        last.what = .{ .words = words[0 .. 200 + 10 * index] };
        var lease = ui.lease(root).?;
        lease.context.notify();
        lease.release();
        // Any event, because the time that it takes to answer is what is wanted.
        const y: f32 = if (index % 2 == 0) 300 else 301;
        sample.* = try desk.measure(.{ .pointer_moved = .{ .x = 500, .y = y } });
    }
    desk.report("the last message grows", 200);
    _ = try desk.stroke("ctrl+l");
    const fonts = &ui.inner.fonts.?.composer.fonts;
    const wanted = fonts.wanted_count;
    const asked = fonts.pieces_count;
    for (desk.samples[0..200], 0..) |*sample, index| {
        sample.* = if (index % 2 == 0) try desk.stroke("home") else try desk.stroke("end");
    }
    desk.report("home and end", 200);
    std.debug.print("pieces of text that were remembered: {d} of {d}\n", .{
        fonts.wanted_count - wanted - (fonts.pieces_count - asked),
        fonts.wanted_count - wanted,
    });
}
