//! A chat: long messages, photos, a chart, and older messages that come when they are asked for.
//! The example opens it, and the checks of phase 10 use it with the keyboard alone, with the mouse
//! alone, and in a reference image (G10.1).
//!
//! Nobody answers. What is written lives in memory and goes away with the window.

const std = @import("std");
const gpuzi = @import("gpuzi");
pub const Talk = @import("chat_talk.zig").Talk;
pub const Message = @import("chat_talk.zig").Message;

pub const size: gpuzi.Size = .{ .width = 720, .height = 640 };
pub const background: gpuzi.Color = .{ .red = 30, .green = 30, .blue = 46 };
const mantle: gpuzi.Color = .{ .red = 24, .green = 24, .blue = 37 };
const line: gpuzi.Color = .{ .red = 49, .green = 50, .blue = 68 };
const quiet: gpuzi.Color = .{ .red = 147, .green = 153, .blue = 178 };
const blue: gpuzi.Color = .{ .red = 137, .green = 180, .blue = 250 };
const of_mine: gpuzi.Color = .{ .red = 52, .green = 66, .blue = 104 };
const of_others: gpuzi.Color = .{ .red = 43, .green = 44, .blue = 62 };
const theme: gpuzi.Theme = .{ .text = .{
    .size = 14,
    .color = .{ .red = 205, .green = 214, .blue = 244 },
} };

pub const photos = [_]struct { name: []const u8, bytes: []const u8 }{
    .{ .name = "The hills in the evening", .bytes = @embedFile("chat_photos/evening.jpg") },
    .{ .name = "The hills in the morning", .bytes = @embedFile("chat_photos/morning.webp") },
    .{ .name = "Waves", .bytes = @embedFile("chat_photos/waves.gif") },
};

pub const Command = enum { send, go_to_messages, write, show_older };

pub const shortcuts = gpuzi.shortcuts(Command, .{
    .{ "ctrl+enter", .send },
    .{ "ctrl+l", .go_to_messages },
    .{ "ctrl+m", .write },
    .{ "ctrl+o", .show_older },
});

/// How much the chat may hold. Everything is reserved at the start.
pub const Room = struct {
    older_max: u32 = 1_000,
    newer_max: u32 = 1_000,
    written_bytes_max: u32 = 64 << 10,
    /// Photos besides the ones of `photos`, for who measures.
    images_max: u32 = photos.len,
    pixels_bytes_max: u32 = 6 << 20,
};

const bytes_per_message_max = 4 << 10;

/// Also for the library that is loaded again while the chat is open.
pub const entities: []const gpuzi.Kind = &.{
    .of(Chat, 1),
    .of(gpuzi.TextArea, 1),
    .of(gpuzi.Button, 2),
};

pub fn options(room: Room) gpuzi.Ui.Options {
    return .{
        .entities = entities,
        .limits = .{ .nodes = 2_048, .keys = 128 },
        .images = .{
            .count_max = room.images_max,
            .pixels_bytes_max = room.pixels_bytes_max,
            .file_bytes_max = 128 << 10,
        },
        .shortcuts = shortcuts,
    };
}

pub const Chat = struct {
    const Builder = gpuzi.Builder;
    pub const Context = gpuzi.Context(Chat);

    pub const list_key = 1;
    const photo_key = 2;
    /// The keys of the messages come after the others, and are their numbers.
    pub const message_key = 1 << 32;

    state: struct {
        area: gpuzi.Entity(gpuzi.TextArea),
        send: gpuzi.Entity(gpuzi.Button),
        older: gpuzi.Entity(gpuzi.Button),
        /// The number of the message that the keyboard is at.
        chosen: i64,
        /// The photo that is seen alone, in `Data.images`.
        opened: ?u32 = null,
    },
    data: Data,

    const Data = struct {
        talk: *Talk,
        images: []const gpuzi.LoadedImage,
        /// What is before the first message, and how much of it did not come yet.
        before: []const Message,
        before_left: u32,
        /// From 0, at the bottom, to 1.
        chart: []const f32,
        allocator: std.mem.Allocator,
    };

    pub fn deinit(chat: *Chat) void {
        const data = &chat.data;
        data.talk.deinit(data.allocator);
        data.allocator.destroy(data.talk);
        data.allocator.free(data.images);
        chat.* = undefined;
    }

    /// What was said is only added to, so where it starts and where it ends is enough to go back.
    const Kept = extern struct {
        numbered_from: i64,
        first: u32,
        end: u32,
        written_size: u32,
        before_left: u32,
    };

    pub fn snapshot(chat: *const Chat, room: []u8) ?usize {
        const talk = chat.data.talk;
        const kept: Kept = .{
            .numbered_from = talk.numbered_from,
            .first = talk.first,
            .end = talk.end,
            .written_size = talk.written_size,
            .before_left = chat.data.before_left,
        };
        if (room.len < @sizeOf(Kept)) return null;
        @memcpy(room[0..@sizeOf(Kept)], std.mem.asBytes(&kept));
        return @sizeOf(Kept);
    }

    pub fn restore(chat: *Chat, bytes: []const u8) void {
        const kept = std.mem.bytesToValue(Kept, bytes[0..@sizeOf(Kept)]);
        const talk = chat.data.talk;
        talk.numbered_from = kept.numbered_from;
        talk.first = kept.first;
        talk.end = kept.end;
        talk.written_size = kept.written_size;
        chat.data.before_left = kept.before_left;
    }

    pub fn act(chat: *Chat, context: *Context, command: Command) void {
        switch (command) {
            .send => chat.send(context),
            .go_to_messages => context.ask_focus(list_key),
            .write => context.store.ask_focus(chat.state.area, gpuzi.TextArea.key),
            .show_older => chat.show_older(context),
        }
    }

    pub fn send(chat: *Chat, context: *Context) void {
        const words = std.mem.trim(u8, context.read(chat.state.area).?.text(), " \n");
        if (words.len == 0) return;
        // A full chat keeps what is written where it is.
        if (!chat.data.talk.write(words)) return;
        {
            var area = context.lease(chat.state.area).?;
            defer area.release();
            area.value.set_text(&area.context, "") catch unreachable;
        }
        chat.go_to(context, chat.last());
        context.store.ask_focus(chat.state.area, gpuzi.TextArea.key);
    }

    pub fn show_older(chat: *Chat, context: *Context) void {
        const data = &chat.data;
        const step = 20;
        const start = data.before_left -| step;
        const older = data.before[start..data.before_left];
        data.before_left -= data.talk.put_before(older);
        context.notify();
    }

    pub fn move(chat: *Chat, context: *Context, action: gpuzi.ControlAction) void {
        if (chat.state.opened != null) {
            if (action == .close) chat.close_photo(context);
            return;
        }
        const first = chat.data.talk.numbered_from;
        const page = 5;
        const at = chat.state.chosen;
        chat.go_to(context, switch (action) {
            .previous => at - 1,
            .next => at + 1,
            .page_previous => at - page,
            .page_next => at + page,
            .first => first,
            .last => chat.last(),
            .close => return,
        });
    }

    fn last(chat: *const Chat) i64 {
        const talk = chat.data.talk;
        return talk.numbered_from + @as(i64, talk.end - talk.first) - 1;
    }

    fn go_to(chat: *Chat, context: *Context, number: i64) void {
        const first = chat.data.talk.numbered_from;
        chat.state.chosen = std.math.clamp(number, first, @max(first, chat.last()));
        context.reveal_row(list_key, @intCast(chat.state.chosen - first));
        context.notify();
    }

    /// Enter, with the focus in the messages.
    pub fn open_chosen(chat: *Chat, context: *Context) void {
        const talk = chat.data.talk;
        const index: usize = @intCast(chat.state.chosen - talk.numbered_from);
        chat.press_message(context, index);
    }

    pub fn press_message(chat: *Chat, context: *Context, index: u64) void {
        const talk = chat.data.talk;
        const all = talk.messages();
        if (index >= all.len) return;
        chat.state.chosen = talk.numbered_from + @as(i64, @intCast(index));
        context.ask_focus(list_key);
        switch (all[index].what) {
            .photo => |photo| {
                chat.state.opened = photo;
                context.ask_focus(photo_key);
            },
            .words, .chart => {},
        }
        context.notify();
    }

    pub fn close_photo(chat: *Chat, context: *Context) void {
        chat.state.opened = null;
        context.ask_focus(list_key);
        context.notify();
    }

    pub fn describe(chat: *const Chat, context: *const Context, builder: *Builder) !void {
        try builder.open(.{
            .key = 9,
            .keys = &.{ .answers = context.answers(Command, std.enums.values(Command), .act) },
        });
        try chat.describe_header(builder);
        try chat.describe_messages(context, builder);
        try chat.describe_composer(builder);
        if (chat.state.opened) |photo| try chat.describe_photo(context, builder, photo);
        builder.close();
    }

    fn describe_header(chat: *const Chat, builder: *Builder) !void {
        try builder.open(.{
            .style = .{
                .direction = .row,
                .align_items = .center,
                .justify_content = .space_between,
                .padding = .{ .left = 16, .top = 8, .right = 10, .bottom = 8 },
                .shrink = 0,
            },
            .fill = mantle,
            .border_color = line,
            .paint = &.{ .sides = .{ .bottom = 1 } },
        });
        var title = theme.text_of(true);
        title.size = 15;
        try builder.leaf(.{ .text = .{ .bytes = "Walks on Sunday", .style = title } });
        if (chat.data.before_left > 0) try builder.leaf(.{ .view = chat.state.older.view() });
        builder.close();
    }

    fn describe_messages(chat: *const Chat, context: *const Context, builder: *Builder) !void {
        const talk = chat.data.talk;
        const all = talk.messages();
        const has_focus = builder.has_focus(list_key);
        const rows = try builder.open_measured_rows(.{
            .key = list_key,
            .style = .{
                .grow = 1,
                .basis = .{ .points = 0 },
                .min_height = .{ .points = 0 },
                .padding = .{ .left = 14, .top = 10, .right = 14, .bottom = 10 },
            },
            .on_click = context.on(.open_chosen),
            .keys = &.{
                .takes_focus = true,
                .answers = context.answers(gpuzi.ControlAction, gpuzi.ControlAction.all, .move),
            },
            .scroll = &.{ .thumb = theme.border },
        }, .{
            .count = @intCast(all.len),
            .least_height = 40,
            .numbered_from = talk.numbered_from,
            .stays = .at_its_end,
        });
        try builder.say(.{ .role = .list, .name = "Messages" });
        for (rows.first..rows.end) |index| {
            const number = talk.numbered_from + @as(i64, @intCast(index));
            const is_chosen = has_focus and number == chat.state.chosen;
            try chat.describe_message(context, builder, all, @intCast(index), is_chosen);
        }
        builder.close();
    }

    fn describe_message(
        chat: *const Chat,
        context: *const Context,
        builder: *Builder,
        all: []const Message,
        index: u32,
        is_chosen: bool,
    ) !void {
        const message = &all[index];
        const number = chat.data.talk.numbered_from + index;
        // Closer to the one before it when the same person goes on.
        const goes_on = index > 0 and all[index - 1].is_mine == message.is_mine;
        try builder.open(.{
            .key = message_key +% @as(u64, @bitCast(number)),
            .style = .{
                .direction = .row,
                .justify_content = if (message.is_mine) .end else .start,
                .padding = .{ .top = if (goes_on) 3 else 12 },
            },
        });
        try builder.say(.{
            .role = .list_item,
            .states = .{ .is_chosen = is_chosen },
            .row = .{ .index = index, .count = @intCast(all.len) },
        });
        const is_words = message.what == .words;
        const inside: @FieldType(gpuzi.Element, "style") = .{
            // Lines longer than this are hard to follow, however wide the window is.
            .max_width = .{ .points = 560 },
            .padding = if (is_words)
                .{ .left = 12, .top = 8, .right = 12, .bottom = 8 }
            else
                .all(4),
        };
        try builder.open(.{
            .style = inside,
            .fill = if (message.is_mine) of_mine else of_others,
            .radius = 12,
            .border_width = 1,
            .border_color = if (is_chosen) theme.focus else .transparent,
            .on_click = context.on_with(.press_message, index),
            .pointer = if (message.what == .photo) .pointer else .default,
        });
        switch (message.what) {
            .words => |words| try builder.leaf(.{ .text = .{
                .bytes = words,
                .style = .{ .size = 14, .line_height = 1.4, .color = theme.text.color },
            } }),
            .photo => |photo| {
                const shown = chat.fitting(photo, 320, 240);
                try builder.leaf(.{
                    .style = .{
                        .width = .{ .points = shown[0] },
                        .height = .{ .points = shown[1] },
                    },
                    .image = chat.data.images[photo].image,
                });
                try builder.say(.{ .role = .image, .name = name_of(photo) });
            },
            .chart => try chat.describe_chart(builder),
        }
        builder.close();
        builder.close();
    }

    fn name_of(photo: u32) []const u8 {
        return if (photo < photos.len) photos[photo].name else "A photo";
    }

    /// As large as it fits, with its own proportions.
    fn fitting(chat: *const Chat, photo: u32, width: f32, height: f32) [2]f32 {
        const image = chat.data.images[photo];
        const wide: f32 = @floatFromInt(image.width);
        const high: f32 = @floatFromInt(image.height);
        const scale = @min(1, width / wide, height / high);
        return .{ @round(wide * scale), @round(high * scale) };
    }

    /// How far was walked each day: what is under the line, the line, and where it ends.
    fn describe_chart(chat: *const Chat, builder: *Builder) !void {
        const values = chat.data.chart;
        try builder.open(.{ .style = .{
            .width = .{ .points = 440 },
            .max_width = .{ .percent = 100 },
            .padding = .all(8),
            .gap = 8,
        } });
        try builder.leaf(.{ .text = .{
            .bytes = "Kilometers of this year",
            .style = .{ .size = 12, .color = quiet },
        } });
        const across: f32 = @floatFromInt(values.len - 1);
        const height = 130;
        var pen = try builder.open_drawing(.{ .style = .{
            .height = .{ .points = height },
            .padding = .all(4),
        } }, .{ across, 1 });
        try builder.say(.{ .role = .image, .name = "Kilometers of this year, a chart" });
        for (0..5) |index| {
            const y = @as(f32, @floatFromInt(index)) / 4;
            try pen.move(.{ 0, y });
            try pen.line(.{ across, y });
        }
        try pen.paint(.{ .line = .{ .color = faded(quiet, 70), .dashes = &.{ 3, 4 } } });
        try chat.follow(&pen);
        try pen.line(.{ across, 1 });
        try pen.line(.{ 0, 1 });
        try pen.close();
        try pen.paint(.{ .fill = .{
            .color = faded(blue, 110),
            .gradient = .{ .to = faded(blue, 0) },
        } });
        try chat.follow(&pen);
        try pen.paint(.{ .line = .{ .color = blue, .width = 2, .join = .round, .cap = .round } });
        builder.close();
        builder.close();
    }

    fn follow(chat: *const Chat, pen: *gpuzi.Pen) !void {
        for (chat.data.chart, 0..) |value, x| try pen.line(.{ @floatFromInt(x), 1 - value });
    }

    fn faded(color: gpuzi.Color, alpha: u8) gpuzi.Color {
        var result = color;
        result.alpha = alpha;
        return result;
    }

    fn describe_composer(chat: *const Chat, builder: *Builder) !void {
        try builder.open(.{
            .style = .{
                .direction = .row,
                .align_items = .end,
                .gap = 10,
                .padding = .all(10),
                .shrink = 0,
            },
            .fill = mantle,
            .border_color = line,
            .paint = &.{ .sides = .{ .top = 1 } },
        });
        try builder.leaf(.{ .view = chat.state.area.view(), .style = .{
            .grow = 1,
            .basis = .{ .points = 0 },
            .min_width = .{ .points = 0 },
        } });
        try builder.leaf(.{ .view = chat.state.send.view(), .style = .{ .shrink = 0 } });
        builder.close();
    }

    /// Over everything else. A click anywhere closes it.
    fn describe_photo(
        chat: *const Chat,
        context: *const Context,
        builder: *Builder,
        photo: u32,
    ) !void {
        const room = context.size_of(photo_key) orelse .{ 0, 0 };
        const shown = chat.fitting(photo, @max(1, room[0] - 48), @max(1, room[1] - 48));
        try builder.open(.{
            .key = photo_key,
            .style = .{
                .position = .absolute,
                .inset = .{
                    .left = .{ .points = 0 },
                    .top = .{ .points = 0 },
                    .right = .{ .points = 0 },
                    .bottom = .{ .points = 0 },
                },
                .align_items = .center,
                .justify_content = .center,
            },
            .fill = .{ .red = 12, .green = 12, .blue = 20, .alpha = 235 },
            .on_click = context.on(.close_photo),
            .keys = &.{
                .takes_focus = true,
                .measures_size = true,
                .answers = context.answers(gpuzi.ControlAction, gpuzi.ControlAction.all, .move),
            },
        });
        try builder.say(.{ .role = .image, .name = name_of(photo) });
        if (room[0] > 0) try builder.leaf(.{
            .style = .{
                .width = .{ .points = shown[0] },
                .height = .{ .points = shown[1] },
                .shrink = 0,
            },
            .image = chat.data.images[photo].image,
        });
        builder.close();
    }
};

/// What the chat starts with.
pub const Given = struct {
    messages: []const Message,
    before: []const Message = &.{},
    chart: []const f32,
};

/// `ui` frees everything when it ends.
pub fn create(
    ui: *gpuzi.Ui,
    allocator: std.mem.Allocator,
    room: Room,
    given: Given,
) !gpuzi.Entity(Chat) {
    const store = &ui.store;
    const talk = try allocator.create(Talk);
    errdefer allocator.destroy(talk);
    talk.* = try .init(allocator, room.older_max, room.newer_max, room.written_bytes_max);
    errdefer talk.deinit(allocator);
    for (given.messages) |message| if (!talk.add(message)) return error.TooManyMessages;
    const images = try allocator.alloc(gpuzi.LoadedImage, room.images_max);
    errdefer allocator.free(images);
    for (images, 0..) |*image, index| {
        const name = try ui.load_image(photos[index % photos.len].bytes);
        const sides = ui.images.size_of(name).?;
        image.* = .{ .image = name, .width = sides[0], .height = sides[1] };
    }
    const area = try create_area(ui, allocator);
    const send = try create_button(ui, "Send");
    const older = try create_button(ui, "Show older");
    const chat = try store.create(Chat, .{
        .state = .{
            .area = area,
            .send = send,
            .older = older,
            .chosen = @as(i64, @intCast(given.messages.len)) - 1,
        },
        .data = .{
            .talk = talk,
            .images = images,
            .before = given.before,
            .before_left = @intCast(given.before.len),
            .chart = given.chart,
            .allocator = allocator,
        },
    });
    for ([_]gpuzi.Entity(gpuzi.Button){ send, older }, 0..) |button, index| {
        var lease = store.lease(button).?;
        defer lease.release();
        lease.value.state.on_press = if (index == 0) chat.on(.send) else chat.on(.show_older);
    }
    return chat;
}

fn create_button(ui: *gpuzi.Ui, label: []const u8) !gpuzi.Entity(gpuzi.Button) {
    return ui.store.create(gpuzi.Button, .{ .data = .{ .label = label, .theme = theme } });
}

fn create_area(ui: *gpuzi.Ui, allocator: std.mem.Allocator) !gpuzi.Entity(gpuzi.TextArea) {
    var made: gpuzi.TextArea = try .init(allocator, .{
        .bytes_max = bytes_per_message_max,
        .placeholder = "Write a message. Ctrl+Enter sends it",
        .name = "Message",
        .text = .{ .size = 14, .line_height = 1.4, .color = theme.text.color },
        .placeholder_color = quiet,
        .caret_color = theme.accent,
        .border_focused = theme.focus,
        .box = .{
            .style = .{
                .height = .{ .points = 58 },
                .padding = .{ .left = 10, .top = 7, .right = 10, .bottom = 7 },
            },
            .fill = background,
            .radius = 8,
            .border_width = 1,
            .border_color = line,
            .scroll = &.{ .thumb = theme.border },
        },
    });
    return ui.store.create(gpuzi.TextArea, made) catch |failure| {
        made.deinit();
        return failure;
    };
}
