//! Two apps that copy and paste pictures, from a click to the pixels that are drawn (U21). The
//! names and the pipes of a real desktop are in `tests/faults/typing.zig`.
//!
//! clipboard [--ledger FILE]

const std = @import("std");
const gpuzi = @import("gpuzi");
const ledger = @import("ledger");
const Stage = @import("stage").Stage(Album);

const Wish = enum(u8) { copy, paste, paste_text, paste_both, forget };
const file_size_max = 64 << 10;
const seeds = 200;

/// Each row does one thing with the only picture that it shows.
const Album = struct {
    state: State = .{},

    const Context = gpuzi.Context(Album);

    const State = struct {
        shown: ?gpuzi.LoadedImage = null,
        copied_count: u32 = 0,
        pasted_count: u32 = 0,
        refused_count: u32 = 0,
        text: [32]u8 = undefined,
        text_size: u32 = 0,
        answer: ?gpuzi.PasteAnswer = null,
    };

    pub fn describe(album: *const Album, context: *const Context, builder: *gpuzi.Builder) !void {
        try builder.open(.{ .style = .{ .direction = .column, .align_items = .start } });
        for (std.enums.values(Wish)) |wish| try builder.leaf(.{
            .key = @backingInt(wish) + 1,
            .style = .{ .width = .{ .points = 100 }, .height = .{ .points = 10 } },
            .on_click = context.on_with(.ask, wish),
        });
        if (album.state.shown) |shown| try builder.leaf(.{
            .style = .{
                .width = .{ .points = @floatFromInt(shown.width) },
                .height = .{ .points = @floatFromInt(shown.height) },
            },
            .image = shown.image,
        });
        builder.close();
    }

    pub fn ask(album: *Album, context: *Context, wish: Wish) void {
        switch (wish) {
            .copy => if (album.state.shown) |shown| {
                album.state.copied_count += @intFromBool(context.copy_image(shown.image));
            },
            .paste => context.ask_paste_image(context.on(.pasted)),
            .paste_text => context.ask_paste(context.on(.written)),
            // The second one is what the user wants now.
            .paste_both => {
                context.ask_paste(context.on(.written));
                context.ask_paste_image(context.on(.pasted));
            },
            .forget => album.forget(context),
        }
    }

    fn forget(album: *Album, context: *Context) void {
        const shown = album.state.shown orelse return;
        context.forget_image(shown.image);
        album.state.shown = null;
        context.notify();
    }

    pub fn pasted(album: *Album, context: *Context, answer: gpuzi.PasteAnswer) void {
        album.state.answer = answer;
        if (answer != .pasted) return;
        album.forget(context);
        if (context.load_image(context.told())) |image| {
            album.state.shown = image;
            album.state.pasted_count += 1;
        } else |_| album.state.refused_count += 1;
        context.notify();
    }

    pub fn written(album: *Album, context: *Context, answer: gpuzi.PasteAnswer) void {
        album.state.answer = answer;
        if (answer != .pasted) return;
        const text = context.told();
        album.state.text_size = @intCast(@min(text.len, album.state.text.len));
        @memcpy(album.state.text[0..album.state.text_size], text[0..album.state.text_size]);
    }
};

const Case = struct {
    stage: Stage,

    fn init(gpa: std.mem.Allocator) !Case {
        var ui: gpuzi.Ui = try .init(gpa, .{
            .entities = &.{.of(Album, 1)},
            .limits = .{ .nodes = 16, .descriptions = 16 },
            .fonts = null,
            // Room for one picture, so one that is not forgotten is noticed.
            .images = .{
                .count_max = 1,
                .pixels_bytes_max = 40 * 30 * 4,
                .file_bytes_max = file_size_max,
            },
        });
        errdefer ui.deinit(gpa);
        const root = try ui.create(Album, .{});
        ui.show(root);
        const app: gpuzi.testing.HeadlessApp = try .init(gpa, .{
            .size = .{ .width = 100, .height = 100 },
            .clipboard_bytes_max = 32,
            .clipboard_picture_bytes_max = file_size_max,
        });
        return .{ .stage = .{ .ui = ui, .app = app, .root = root } };
    }

    fn deinit(case: *Case, gpa: std.mem.Allocator) void {
        case.stage.deinit(gpa);
    }

    fn click(case: *Case, wish: Wish) !void {
        try case.stage.run(&.{});
        try case.stage.click(case.stage.root.view(), @backingInt(wish) + 1);
        try case.stage.run(&.{});
    }

    /// As if another program had copied it.
    fn give(case: *Case, picture: []const u8) !void {
        try case.stage.app.clipboard().write_picture(picture);
    }

    fn copied(case: *Case) []const u8 {
        return case.stage.app.kept.kept.get(.clipboard).bytes;
    }

    fn state(case: *const Case) Album.State {
        return case.stage.state();
    }

    /// The picture that the window shows, at its own size.
    fn pixels(case: *Case) ![]const u8 {
        const shown = case.state().shown orelse return error.NothingShown;
        const ui = &case.stage.ui;
        const size = .{ shown.width, shown.height };
        return ui.inner.images.draw(shown.image, size, null, null).?.pixels;
    }

    fn is_picture_drawn(case: *const Case) bool {
        for (case.stage.app.shown()) |primitive| if (primitive.kind == .picture) return true;
        return false;
    }
};

fn expect(is_true: bool, comptime what: []const u8) !void {
    if (is_true) return;
    std.debug.print("clipboard: not so: {s}\n", .{what});
    return error.CheckFailed;
}

/// 40 x 30, with every color and a part that is half clear.
fn paint(pixels: *[40 * 30 * 4]u8) void {
    for (0..30) |y| for (0..40) |x| {
        const alpha: u8 = if (x < 20) 255 else 128;
        const pixel = [4]u8{ @intCast(x * 6), @intCast(y * 8), @intCast((x * y) % 256), alpha };
        pixels[(y * 40 + x) * 4 ..][0..4].* = pixel;
    };
}

fn from_one_to_another(gpa: std.mem.Allocator) !void {
    var painter: Case = try .init(gpa);
    defer painter.deinit(gpa);
    var album: Case = try .init(gpa);
    defer album.deinit(gpa);
    try painter.click(.copy);
    try expect(painter.copied().len == 0, "there is nothing to copy without a picture");
    var pixels: [40 * 30 * 4]u8 = undefined;
    paint(&pixels);
    const drawn = try painter.stage.ui.load_pixels(.{
        .rgba = &pixels,
        .width = 40,
        .height = 30,
    });
    {
        var lease = painter.stage.ui.lease(painter.stage.root).?;
        defer lease.release();
        lease.value.state.shown = .{ .image = drawn, .width = 40, .height = 30 };
        lease.context.notify();
    }
    try painter.click(.copy);
    try expect(painter.state().copied_count == 1, "a picture is copied");
    try album.give(painter.copied());
    try album.click(.paste_text);
    try expect(album.state().text_size == 0, "a picture is no text");
    try expect(album.state().answer == .nothing, "and who asked for one hears it");
    // Each one takes the room of the last one.
    for (1..4) |count| {
        try album.click(.paste);
        try expect(album.state().pasted_count == count, "a picture is pasted again and again");
    }
    try expect(album.is_picture_drawn(), "what is pasted is drawn");
    try std.testing.expectEqualSlices(u8, try painter.pixels(), try album.pixels());
    // And back, through the file that the second one writes.
    try album.click(.copy);
    try expect(std.mem.eql(u8, painter.copied(), album.copied()), "the file is the same again");
    try album.click(.forget);
    try expect(!album.is_picture_drawn(), "one that is forgotten is gone");
}

fn what_is_wanted_last(gpa: std.mem.Allocator) !void {
    var album: Case = try .init(gpa);
    defer album.deinit(gpa);
    try album.stage.app.clipboard().write(.clipboard, "some words");
    try album.click(.paste);
    try expect(album.state().pasted_count + album.state().refused_count == 0, "a text is none");
    try expect(album.state().answer == .nothing, "and who asked for one hears it");
    try album.click(.paste_text);
    try expect(album.state().answer == .pasted, "who asked for the text has it");
    try std.testing.expectEqualStrings("some words", album.state().text[0..10]);
    // The text answers first, and nobody waits for it any more.
    try album.give("\xffnot a picture");
    try album.click(.paste_both);
    try expect(album.state().refused_count == 1, "the last one that was asked for arrives");
}

/// Another program says that it is a picture.
fn anything(gpa: std.mem.Allocator, seed: u64) !void {
    var prng: std.Random.DefaultPrng = .init(seed);
    const random = prng.random();
    var album: Case = try .init(gpa);
    defer album.deinit(gpa);
    var pixels: [40 * 30 * 4]u8 = undefined;
    paint(&pixels);
    const image = try album.stage.ui.load_pixels(.{
        .rgba = &pixels,
        .width = 40,
        .height = 30,
    });
    var file: [file_size_max]u8 = undefined;
    const whole = album.stage.ui.inner.images.encode(image) orelse return error.NotEncoded;
    @memcpy(file[0..whole.len], whole);
    const size = whole.len;
    try expect(album.stage.ui.inner.images.forget(image), "the picture was there");
    for (0..8) |_| {
        var damaged = file;
        for (0..random.uintLessThan(u32, 4)) |_| {
            damaged[random.uintLessThan(usize, size)] = random.int(u8);
        }
        const cut = if (random.boolean()) size else 1 + random.uintLessThan(usize, size);
        try album.give(damaged[0..cut]);
        const before = album.state();
        try album.click(.paste);
        const after = album.state();
        const answers = after.pasted_count + after.refused_count;
        try expect(answers == before.pasted_count + before.refused_count + 1, "each one answers");
    }
    // Whatever came before, a good one still has its room.
    try album.give(file[0..size]);
    try album.click(.paste);
    try expect(album.state().shown != null, "a good one is shown after the bad ones");
}

pub fn main(init: std.process.Init) !void {
    const arena = init.arena.allocator();
    const words = try init.minimal.args.toSlice(arena);
    var ledger_path: ?[]const u8 = null;
    if (words.len == 3 and std.mem.eql(u8, words[1], "--ledger")) {
        ledger_path = words[2];
    } else if (words.len != 1) return error.WrongArguments;
    var debug: std.heap.DebugAllocator(.{}) = .init;
    const gpa = debug.allocator();
    try from_one_to_another(gpa);
    try what_is_wanted_last(gpa);
    std.debug.print("clipboard: a picture goes from one app to another and back\n", .{});
    for (0..seeds) |seed| anything(gpa, seed) catch |failure| {
        std.debug.print("clipboard: with seed {d}\n", .{seed});
        return failure;
    };
    std.debug.print("clipboard: {d} programs that copy anything as a picture\n", .{seeds});
    if (debug.deinit() == .leak) return error.MemoryLeaked;
    if (ledger_path) |path| try ledger.write(init.io, path, &.{"clipboard.pictures"});
}
