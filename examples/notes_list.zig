//! The list of the notes. It takes the focus as one thing, and the arrows go from note to note.

const std = @import("std");
const gpuzi = @import("gpuzi");
const Book = @import("notes_book.zig").Book;
const style = @import("notes_style.zig");

pub const NoteList = struct {
    pub const Context = gpuzi.Context(NoteList);

    pub const list_key = 1;
    /// The keys of the rows come after the one of the list.
    pub const row_key = 2;
    const row_height = 46;
    const padding = 6;

    state: struct {
        /// Told when another note is chosen.
        on_choose: ?gpuzi.Handler = null,
        /// Told by enter, and by a click on the one that is chosen.
        on_open: ?gpuzi.Handler = null,
    } = .{},
    data: struct { book: *Book, theme: gpuzi.Theme },

    /// The book belongs to the notes, so there is nothing to free.
    pub fn deinit(list: *NoteList) void {
        list.* = undefined;
    }

    pub fn act(list: *NoteList, context: *Context, action: gpuzi.ControlAction) void {
        const book = list.data.book;
        const last = book.count -| 1;
        const page = 8;
        list.choose(context, switch (action) {
            .previous => book.chosen -| 1,
            .next => @min(book.chosen + 1, last),
            .page_previous => book.chosen -| page,
            .page_next => @min(book.chosen + page, last),
            .first => 0,
            .last => last,
            .close => return,
        });
    }

    pub fn choose(list: *NoteList, context: *Context, row: u32) void {
        const book = list.data.book;
        if (row >= book.count or row == book.chosen) return;
        book.chosen = row;
        list.reveal(context);
        if (list.state.on_choose) |handler| context.tell(handler);
    }

    pub fn reveal(list: *NoteList, context: *Context) void {
        const book = list.data.book;
        if (book.count > 0) context.reveal_row(list_key, book.chosen);
        context.notify();
    }

    pub fn press_row(list: *NoteList, context: *Context, row: u32) void {
        list.choose(context, row);
        context.ask_focus(list_key);
    }

    /// Enter, with the focus.
    pub fn open(list: *NoteList, context: *Context) void {
        if (list.state.on_open) |handler| context.tell(handler);
    }

    /// The note at some points from the top of the list, if there is one.
    pub fn row_at(list: *const NoteList, context: *const Context, y: f32) ?u32 {
        const scrolled = context.scroll_of(list_key) orelse return null;
        const row = @floor((y - padding + scrolled[1]) / row_height);
        if (row < 0 or row >= @as(f64, @floatFromInt(list.data.book.count))) return null;
        return @intFromFloat(row);
    }

    pub fn describe(
        list: *const NoteList,
        context: *const Context,
        builder: *gpuzi.Builder,
    ) !void {
        const book = list.data.book;
        const theme = &list.data.theme;
        const has_focus = builder.has_focus(list_key);
        const rows = try builder.open_rows(.{
            .key = list_key,
            .style = .{
                .grow = 1,
                .basis = .{ .points = 0 },
                .min_height = .{ .points = 0 },
                .padding = .all(padding),
            },
            .on_click = context.on(.open),
            .keys = &.{
                .takes_focus = true,
                .answers = context.answers(gpuzi.ControlAction, gpuzi.ControlAction.all, .act),
            },
            .scroll = &.{ .thumb = theme.border },
        }, .{ .count = book.count, .row_height = row_height });
        try builder.say(.{ .role = .list, .name = "Notes" });
        for (rows.first..rows.end) |index| {
            const row: u32 = @intCast(index);
            const is_chosen = row == book.chosen;
            try builder.open(.{
                .key = row_key + row,
                .style = .{
                    .height = .{ .points = row_height },
                    .padding = .{ .left = 10, .top = 5, .right = 10, .bottom = 5 },
                    .justify_content = .center,
                },
                .fill = if (is_chosen) theme.surface else .transparent,
                .hovered_fill = theme.surface,
                .radius = theme.radius,
                .border_width = 1,
                .border_color = if (is_chosen and has_focus) theme.focus else .transparent,
                .on_click = context.on_with(.press_row, row),
            });
            try builder.say(.{
                .role = .list_item,
                .states = .{ .is_chosen = is_chosen },
                .row = .{ .index = row, .count = book.count },
            });
            try describe_note(book.text(row), theme, builder);
            builder.close();
        }
        builder.close();
    }

    fn describe_note(bytes: []const u8, theme: *const gpuzi.Theme, builder: *gpuzi.Builder) !void {
        var title = theme.text_of(true);
        title.has_ellipsis = true;
        var more = title;
        more.size = 11;
        more.color = theme.disabled;
        const said = style.title_of(bytes);
        try builder.leaf(.{ .text = .{ .bytes = said, .style = title } });
        const rest = style.rest_of(bytes, said);
        try builder.leaf(.{ .text = .{ .bytes = rest, .style = more } });
    }
};
