//! A picture that changes 30 times each second, as the frames of a video do.

const std = @import("std");
const gpuzi = @import("gpuzi");

const width = 320;
const height = 180;
const frame_ns = std.time.ns_per_s / 30;

/// What a decoder does: it writes a frame as a plane of light and one of colors.
const Decoder = struct {
    light: [width * height]u8 = undefined,
    colors: [width * height / 2]u8 = undefined,

    fn decode(decoder: *Decoder, number: u32) gpuzi.VideoFrame {
        for (&decoder.light, 0..) |*light, index| {
            const place = index % width + index / width + number * 4;
            light.* = @intCast(40 + place % 160);
        }
        for (0..decoder.colors.len / 2) |index| {
            const across = index % (width / 2);
            decoder.colors[index * 2 ..][0..2].* = .{ @intCast(60 + across), 150 };
        }
        return .{
            .width = width,
            .height = height,
            .what = .{ .nv12 = .{
                .light = .{ .bytes = &decoder.light, .row_bytes = width },
                .color = .{ .bytes = &decoder.colors, .row_bytes = width },
            } },
        };
    }
};

const Player = struct {
    const Context = gpuzi.Context(Player);

    state: struct { number: u32 = 0, timer: gpuzi.Timer = .none, is_lost: bool = false } = .{},
    data: struct { decoder: *Decoder },

    /// The decoder is of who made it.
    pub fn deinit(_: *Player) void {}

    pub fn describe(_: *const Player, context: *const Context, builder: *gpuzi.Builder) !void {
        try builder.open(.{ .style = .{ .padding = .all(24) } });
        try builder.open(.{
            .style = .{ .grow = 1 },
            .image = .video(0),
            .radius = 12,
            .paint = &.{ .fit = .cover },
            .on_click = context.on(.play_or_stop),
        });
        try builder.say(.{ .role = .button, .name = "Video" });
        builder.close();
        builder.close();
    }

    pub fn play_or_stop(player: *Player, context: *Context) void {
        const timers = context.timers();
        if (player.state.timer != .none) {
            _ = timers.cancel(player.state.timer);
            player.state.timer = .none;
            return;
        }
        player.state.timer = timers.every(context.on(.show_next), frame_ns) catch .none;
    }

    /// Nothing is described again: only what the video shows is another one.
    pub fn show_next(player: *Player, context: *Context) void {
        player.state.number += 1;
        const frame = player.data.decoder.decode(player.state.number);
        context.show_video(0, frame) catch {
            player.state.is_lost = true;
        };
    }
};

const options: gpuzi.Ui.Options = .{
    .entities = &.{.of(Player, 1)},
    // The largest frame of each video, which is copied.
    .videos = .{ .{ .width_max = width, .height_max = height, .kind = .planes }, null, null, null },
};

fn show_player(ui: *gpuzi.Ui, decoder: *Decoder) !void {
    // Before the first click it shows the first frame.
    try ui.show_video(0, decoder.decode(0));
    ui.show(try ui.create(Player, .{ .data = .{ .decoder = decoder } }));
}

pub fn main(init: std.process.Init) !void {
    var ui: gpuzi.Ui = try .init(init.gpa, options);
    defer ui.deinit(init.gpa);
    var decoder: Decoder = .{};
    try show_player(&ui, &decoder);

    var app: gpuzi.App = undefined;
    try app.init(init.gpa, .{ .title = "Video", .app_id = "org.example.video" }, ui.view());
    defer app.deinit();
    try app.run();
}

const Person = @import("person.zig").Person;
const expect_equal = std.testing.expectEqual;

test "video: it plays from a click to the next one" {
    const gpa = std.testing.allocator;
    var ui: gpuzi.Ui = try .init(gpa, options);
    defer ui.deinit(gpa);
    var decoder: Decoder = .{};
    try show_player(&ui, &decoder);
    var person: Person = try .init(gpa, &ui);
    defer person.deinit();
    try person.clicks("Video");
    try person.waits(1_000);
    const shown = decoder.light[0];
    try std.testing.expect(shown != 40);
    try person.clicks("Video");
    const stopped = decoder.light[0];
    try person.waits(1_000);
    try expect_equal(stopped, decoder.light[0]);
}
