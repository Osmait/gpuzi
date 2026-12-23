//! A chat with long messages, photos of three kinds and a chart (`chat_view.zig`).
//!
//! chat [--validation] [--reload LIBRARY]
//!
//! With `zig-out/lib/libchat.so` as the library (`.dylib` on a Mac), and
//! `zig build chat-code --watch` in another terminal, the window shows each
//! change of `chat_view.zig` without closing.

const std = @import("std");
const gpuzi = @import("gpuzi");
const view = @import("chat_view.zig");

const Message = view.Message;

fn mine(words: []const u8) Message {
    return .{ .is_mine = true, .what = .{ .words = words } };
}

fn theirs(words: []const u8) Message {
    return .{ .is_mine = false, .what = .{ .words = words } };
}

const messages = [_]Message{
    theirs("Did you get home before the rain?"),
    mine("Just. The last part of the way I was running."),
    theirs("This is from the top, a minute before we came down."),
    .{ .is_mine = false, .what = .{ .photo = 0 } },
    mine("That light! And I was looking at my shoes."),
    mine("I went back the next morning, as I said I would. There was nobody. The fog was still " ++
        "in the valley, and it went away so slowly that I had time to sit down, have breakfast " ++
        "and see the whole way that we did on Sunday, from the bridge to the old mill.\n\n" ++
        "Next time we should start there and not at the station. It is a longer way up, but it " ++
        "is in the shade, and there is water twice."),
    .{ .is_mine = true, .what = .{ .photo = 1 } },
    theirs("Then we start there. I counted how much we have walked this year:"),
    .{ .is_mine = false, .what = .chart },
    mine("I would have said less."),
    theirs("And the sea is next."),
    .{ .is_mine = false, .what = .{ .photo = 2 } },
};

const chart = [_]f32{
    0.10, 0.16, 0.13, 0.28, 0.22, 0.35, 0.31, 0.47, 0.40, 0.44, 0.62, 0.55,
    0.58, 0.49, 0.66, 0.74, 0.69, 0.61, 0.78, 0.86, 0.80, 0.72, 0.88, 0.95,
};

const before = older: {
    var all: [60]Message = undefined;
    const said = [_][]const u8{
        "Are we still going on Sunday?",
        "Yes, unless it rains.",
        "I looked at the map. From the station it is two hours up, and then we can come down by " ++
            "the other side and take the train from there.",
        "Good.",
        "I bring the coffee.",
    };
    for (&all, 0..) |*message, index| {
        const words = said[index % said.len];
        message.* = if (index % 3 == 0) mine(words) else theirs(words);
    }
    break :older all;
};

pub fn main(init: std.process.Init) !void {
    const words = try init.minimal.args.toSlice(init.arena.allocator());
    var validation = false;
    var options = view.options(.{});
    var index: usize = 1;
    while (index < words.len) : (index += 1) {
        if (std.mem.eql(u8, words[index], "--validation")) {
            validation = true;
        } else if (std.mem.eql(u8, words[index], "--reload") and index + 1 < words.len) {
            index += 1;
            options.reload = .{ .path = words[index] };
        } else return error.UnknownFlag;
    }
    var ui: gpuzi.Ui = try .init(init.gpa, options);
    defer ui.deinit(init.gpa);
    ui.show(try view.create_chat(&ui, init.gpa, .{}, .{
        .messages = &messages,
        .before = &before,
        .chart = &chart,
    }));
    var complaints: u32 = 0;
    var app: gpuzi.App = undefined;
    try app.init(init.gpa, .{
        .title = "gpuzi chat",
        .app_id = "dev.gpuzi.chat",
        .size = view.size,
        .size_min = .{ .width = 420, .height = 320 },
        .background = view.background,
        .vulkan = .{ .validation = validation, .complaints = &complaints },
    }, ui.view());
    const result = app.run();
    app.deinit();
    try result;
    if (complaints > 0) return error.ValidationComplained;
}
