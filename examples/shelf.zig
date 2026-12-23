//! A place to leave things while they go from one program to another (ADR 0056 and ADR 0057). Files
//! that are let go in it stay as rows, which are dragged out again. One picture is pasted and
//! copied, with the buttons or with Ctrl+V and Ctrl+C.
//!
//! shelf [--validation]

const std = @import("std");
const gpuzi = @import("gpuzi");

const background: gpuzi.Color = .{ .red = 17, .green = 17, .blue = 27 };
const surface: gpuzi.Color = .{ .red = 30, .green = 30, .blue = 46 };
const raised: gpuzi.Color = .{ .red = 49, .green = 50, .blue = 68 };
const ink: gpuzi.Color = .{ .red = 205, .green = 214, .blue = 244 };
const quiet: gpuzi.Color = .{ .red = 147, .green = 153, .blue = 178 };
const accent: gpuzi.Color = .{ .red = 137, .green = 180, .blue = 250 };

const files_max = 6;
const paths_bytes_max = 4 << 10;
/// Of the longest side of a picture that is pasted.
const picture_side_max = 2_048;
const picture_height = 140;

const Action = enum { copy, paste };

const shortcuts = gpuzi.shortcuts(Action, .{
    .{ "ctrl+c", .copy },
    .{ "ctrl+v", .paste },
});

const News = enum {
    empty,
    files,
    some_files,
    not_dragged,
    copied,
    not_copied,
    pasted,
    not_pasted,

    fn words(news: News) []const u8 {
        return switch (news) {
            .empty => "Drop files here, or paste a picture",
            .files => "Drag them to another program",
            .some_files => "Not all of them fit here",
            .not_dragged => "It cannot be dragged",
            .copied => "The picture is copied",
            .not_copied => "The picture is too large",
            .pasted => "The picture is pasted",
            .not_pasted => "That is not a picture that fits here",
        };
    }
};

const Shelf = struct {
    const Context = gpuzi.Context(Shelf);
    const Builder = gpuzi.Builder;

    const shelf_key = 1;
    const picture_key = 2;
    const row_key = 10;

    state: struct {
        copy: gpuzi.Entity(gpuzi.Button),
        paste: gpuzi.Entity(gpuzi.Button),
        /// One after the other, in `paths`.
        sizes: [files_max]u32 = @splat(0),
        files_count: u32 = 0,
        paths: [paths_bytes_max]u8 = undefined,
        is_over: bool = false,
        picture: ?gpuzi.LoadedImage = null,
        news: News = .empty,
    },

    fn path_of(shelf: *const Shelf, index: u32) []const u8 {
        var start: u32 = 0;
        for (shelf.state.sizes[0..index]) |size| start += size;
        return shelf.state.paths[start..][0..shelf.state.sizes[index]];
    }

    /// What is let go takes the place of what was there.
    pub fn take(shelf: *Shelf, context: *Context) void {
        const state = &shelf.state;
        state.files_count = 0;
        state.news = .files;
        var used: u32 = 0;
        var paths = context.told_paths();
        while (paths.next()) |path| {
            if (state.files_count == files_max or path.len > state.paths.len - used) {
                state.news = .some_files;
                break;
            }
            @memcpy(state.paths[used..][0..path.len], path);
            state.sizes[state.files_count] = @intCast(path.len);
            state.files_count += 1;
            used += @intCast(path.len);
        }
        context.notify();
    }

    pub fn over(shelf: *Shelf, context: *Context, hovered: gpuzi.Hovered) void {
        shelf.state.is_over = hovered.is_over;
        context.notify();
    }

    pub fn drag_out(shelf: *Shelf, context: *Context, index: u32) void {
        if (context.start_drag(.{ .files = &.{shelf.path_of(index)} })) return;
        shelf.state.news = .not_dragged;
        context.notify();
    }

    pub fn act(shelf: *Shelf, context: *Context, action: Action) void {
        switch (action) {
            .copy => shelf.copy(context),
            .paste => shelf.paste(context),
        }
    }

    pub fn paste(_: *Shelf, context: *Context) void {
        context.ask_paste_image(context.on(.pasted));
    }

    pub fn copy(shelf: *Shelf, context: *Context) void {
        const picture = shelf.state.picture orelse return;
        const is_copied = context.copy_image(picture.image);
        shelf.state.news = if (is_copied) .copied else .not_copied;
        context.notify();
    }

    pub fn pasted(shelf: *Shelf, context: *Context, _: gpuzi.PasteAnswer) void {
        if (shelf.state.picture) |old| context.forget_image(old.image);
        // Without a picture there are no bytes, which are no image either.
        shelf.state.picture = context.load_image(context.told()) catch null;
        shelf.state.news = if (shelf.state.picture != null) .pasted else .not_pasted;
        context.notify();
    }

    pub fn describe(shelf: *const Shelf, context: *const Context, builder: *Builder) !void {
        const state = &shelf.state;
        try builder.open(.{
            .key = shelf_key,
            .style = .{ .padding = .all(20), .gap = 12, .grow = 1 },
            .keys = &.{
                .takes_focus = true,
                .answers = context.answers(Action, std.enums.values(Action), .act),
                .on_drop = context.on(.take),
                .on_drop_over = context.on_hover(.over, 0),
            },
        });
        defer builder.close();
        try builder.open(.{
            .style = .{ .padding = .all(12), .gap = 6, .grow = 1 },
            .fill = surface,
            .radius = 12,
            .border_width = 2,
            .border_color = if (state.is_over) accent else raised,
        });
        for (0..state.files_count) |index| {
            try shelf.describe_file(context, builder, @intCast(index));
        }
        try builder.leaf(write(state.news.words(), quiet));
        builder.close();
        if (state.picture) |picture| {
            const width: f32 = @floatFromInt(picture.width);
            const height: f32 = @floatFromInt(picture.height);
            const scale = @min(1, picture_height / height, 320 / width);
            try builder.leaf(.{
                .key = picture_key,
                .style = .{
                    .width = .{ .points = width * scale },
                    .height = .{ .points = height * scale },
                },
                .image = picture.image,
            });
            try builder.say(.{ .role = .image, .name = "The picture that was pasted" });
        }
        try builder.open(.{ .style = .{ .direction = .row, .gap = 10 } });
        try builder.leaf(.{ .view = state.paste.view() });
        try builder.leaf(.{ .view = state.copy.view() });
        builder.close();
    }

    fn describe_file(
        shelf: *const Shelf,
        context: *const Context,
        builder: *Builder,
        index: u32,
    ) !void {
        var row = write(std.fs.path.basename(shelf.path_of(index)), ink);
        row.key = row_key + index;
        row.style.padding = .{ .left = 10, .top = 6, .right = 10, .bottom = 6 };
        row.fill = raised;
        row.radius = 8;
        row.pointer = .pointer;
        row.keys = &.{ .on_drag_out = context.on_with(.drag_out, index) };
        try builder.leaf(row);
    }

    fn write(bytes: []const u8, color: gpuzi.Color) gpuzi.Element {
        return .{ .text = .{ .bytes = bytes, .style = .{ .size = 14, .color = color } } };
    }
};

pub fn main(init: std.process.Init) !void {
    const words = try init.minimal.args.toSlice(init.arena.allocator());
    const validation = words.len > 1 and std.mem.eql(u8, words[1], "--validation");
    if (words.len > 1 and !validation) return error.UnknownFlag;
    const file_bytes_max = 8 << 20;
    var ui: gpuzi.Ui = try .init(init.gpa, .{
        .entities = &.{ .of(Shelf, 1), .of(gpuzi.Button, 2) },
        .shortcuts = shortcuts,
        .images = .{
            .count_max = 1,
            .pixels_bytes_max = picture_side_max * picture_side_max * 4,
            .file_bytes_max = file_bytes_max,
        },
    });
    defer ui.deinit(init.gpa);
    const shelf = try ui.create(Shelf, .{ .state = .{
        .paste = try ui.create(gpuzi.Button, .{ .data = .{ .label = "Paste" } }),
        .copy = try ui.create(gpuzi.Button, .{ .data = .{ .label = "Copy" } }),
    } });
    const state = &ui.read(shelf).?.state;
    for ([_]gpuzi.Entity(gpuzi.Button){ state.paste, state.copy }, [_]gpuzi.Handler{
        shelf.on(.paste),
        shelf.on(.copy),
    }) |entity, handler| {
        var button = ui.lease(entity).?;
        defer button.release();
        button.value.state.on_press = handler;
    }
    ui.show(shelf);
    var complaints: u32 = 0;
    var app: gpuzi.App = undefined;
    try app.init(init.gpa, .{
        .title = "gpuzi shelf",
        .app_id = "dev.gpuzi.shelf",
        .size = .{ .width = 380, .height = 440 },
        .background = background,
        .limits = .{ .clipboard_picture_bytes_max = file_bytes_max },
        .vulkan = .{ .validation = validation, .complaints = &complaints },
    }, ui.view());
    const result = app.run();
    app.deinit();
    try result;
    if (complaints > 0) return error.ValidationComplained;
}
