//! A field of one line where a person writes: an entity with its own view, so a letter only
//! describes and shapes the field again.
//!
//! It answers to the actions of `TextAction`, which `shortcuts` gives the usual keys. An app that
//! wants other ones gives its own list for the same actions.

const std = @import("std");
const core = @import("core");
const scene = @import("scene");
const stdx = @import("stdx");
const Editor = @import("editor.zig").Editor;
const Motion = @import("editor.zig").Motion;
const line_glyphs_max = @import("text").line_glyphs_max;
const assert = stdx.assert;

pub const TextAction = enum {
    left,
    right,
    word_left,
    word_right,
    start,
    end,
    select_left,
    select_right,
    select_word_left,
    select_word_right,
    select_start,
    select_end,
    select_all,
    delete_left,
    delete_right,
    delete_word_left,
    delete_word_right,
    copy,
    cut,
    paste,
    undo,
    redo,
    submit,

    const all = std.enums.values(TextAction);
};

pub const shortcuts = core.shortcuts(TextAction, .{
    .{ "left", .left },
    .{ "right", .right },
    .{ "ctrl+left", .word_left },
    .{ "ctrl+right", .word_right },
    .{ "home", .start },
    .{ "end", .end },
    .{ "shift+left", .select_left },
    .{ "shift+right", .select_right },
    .{ "ctrl+shift+left", .select_word_left },
    .{ "ctrl+shift+right", .select_word_right },
    .{ "shift+home", .select_start },
    .{ "shift+end", .select_end },
    .{ "ctrl+a", .select_all },
    .{ "backspace", .delete_left },
    .{ "shift+backspace", .delete_left },
    .{ "delete", .delete_right },
    .{ "ctrl+backspace", .delete_word_left },
    .{ "ctrl+delete", .delete_word_right },
    .{ "ctrl+c", .copy },
    .{ "ctrl+insert", .copy },
    .{ "ctrl+x", .cut },
    .{ "shift+delete", .cut },
    .{ "ctrl+v", .paste },
    .{ "shift+insert", .paste },
    .{ "ctrl+z", .undo },
    .{ "ctrl+shift+z", .redo },
    .{ "ctrl+y", .redo },
    .{ "enter", .submit },
});

pub const TextField = struct {
    pub const Context = core.Context(TextField);

    state: struct {
        /// Run after the text changed, and after `enter`.
        on_change: ?core.Handler = null,
        on_submit: ?core.Handler = null,
    } = .{},
    data: Data,

    const Data = struct {
        allocator: std.mem.Allocator,
        editor: Editor,
        options: Options,
    };

    /// The key of its only element, for `ask_focus`.
    pub const key = 1;

    pub const Options = struct {
        /// How long the text may be. All of it has to fit in one line of `text`.
        bytes_max: u32 = 4 << 10,
        /// Shown while nothing is written. It has to stay.
        placeholder: []const u8 = "",
        text: core.Text.Style = .{},
        placeholder_color: scene.Color = .{ .red = 128, .green = 128, .blue = 128 },
        caret_color: scene.Color = .{ .red = 0, .green = 0, .blue = 0 },
        selection_color: scene.Color = .{ .red = 120, .green = 160, .blue = 255, .alpha = 110 },
        /// Its box. With `border_focused` it shows that it has the focus.
        box: core.Element = .{},
        border_focused: ?scene.Color = null,
        /// What is written is left out of recordings. It is still shown.
        is_private: bool = false,

        /// For what an input method is composing: underlined, with the part that is being chosen as
        /// if it were selected.
        fn marks_of(options: *const Options, joined: *const Editor.Joined) core.Text.Marks {
            const end: Editor.Range = .{ .start = joined.end, .end = joined.end };
            const caret = joined.caret orelse end;
            return .{
                // Also when it is hidden, because the text moves to show where it is.
                .caret = .{
                    .offset = caret.end,
                    .color = if (joined.caret == null) .transparent else options.caret_color,
                },
                .selection = .{
                    .start = caret.start,
                    .end = caret.end,
                    .color = options.selection_color,
                },
                .underline = .{
                    .start = joined.start,
                    .end = joined.end,
                    .color = options.text.color,
                },
            };
        }
    };

    /// Reserves all that it will ever need.
    pub fn init(
        allocator: std.mem.Allocator,
        options: Options,
    ) std.mem.Allocator.Error!TextField {
        assert(options.bytes_max > 0);
        assert(options.bytes_max <= line_glyphs_max);
        assert(options.box.text == null);
        assert(options.box.view == null);
        const room = try allocator.alloc(u8, options.bytes_max);
        errdefer allocator.free(room);
        return .{ .data = .{
            .allocator = allocator,
            .editor = .{ .room = room, .history = try .init(allocator, options.bytes_max) },
            .options = options,
        } };
    }

    pub fn deinit(field: *TextField) void {
        field.data.editor.history.deinit(field.data.allocator);
        field.data.allocator.free(field.data.editor.room);
        field.* = undefined;
    }

    /// What is written. It stays until the field changes.
    pub fn text(field: *const TextField) []const u8 {
        return field.data.editor.bytes();
    }

    /// Writes something else, with the cursor at its end, and tells nobody. What was written before
    /// cannot be brought back with undo, because it may be about another thing.
    pub fn set_text(field: *TextField, context: *Context, given: []const u8) error{TooLong}!void {
        const editor = &field.data.editor;
        const before = editor.*;
        editor.select_all();
        editor.insert(given) catch |failure| {
            editor.* = before;
            return failure;
        };
        editor.history.clear();
        context.notify();
    }

    pub fn write(field: *TextField, context: *Context, typed: core.Typed) void {
        var storage: [core.Typed.size_max]u8 = undefined;
        field.insert(context, typed.slice(&storage));
    }

    /// What the clipboard had, if it had a text.
    pub fn pasted(field: *TextField, context: *Context) void {
        field.data.editor.history.close();
        field.insert(context, context.told());
        field.data.editor.history.close();
    }

    /// A text that does not fit is left out whole. There is nobody to tell.
    fn insert(field: *TextField, context: *Context, given: []const u8) void {
        if (given.len == 0) return;
        field.data.editor.insert(given) catch return;
        field.changed(context);
    }

    fn changed(field: *TextField, context: *Context) void {
        context.notify();
        if (field.state.on_change) |handler| context.tell(handler);
    }

    pub fn act(field: *TextField, context: *Context, action: TextAction) void {
        const editor = &field.data.editor;
        switch (action) {
            .left => editor.move(.left, false),
            .right => editor.move(.right, false),
            .word_left => editor.move(.word_left, false),
            .word_right => editor.move(.word_right, false),
            .start => editor.move(.start, false),
            .end => editor.move(.end, false),
            .select_left => editor.move(.left, true),
            .select_right => editor.move(.right, true),
            .select_word_left => editor.move(.word_left, true),
            .select_word_right => editor.move(.word_right, true),
            .select_start => editor.move(.start, true),
            .select_end => editor.move(.end, true),
            .select_all => editor.select_all(),
            .delete_left => return field.delete(context, .left),
            .delete_right => return field.delete(context, .right),
            .delete_word_left => return field.delete(context, .word_left),
            .delete_word_right => return field.delete(context, .word_right),
            .copy => return context.copy(editor.selected()),
            .cut => {
                if (editor.selection() == null) return;
                context.copy(editor.selected());
                return field.delete(context, .left);
            },
            .paste => return context.ask_paste(context.on(.pasted)),
            .undo => return if (editor.undo()) field.changed(context),
            .redo => return if (editor.redo()) field.changed(context),
            .submit => {
                if (field.state.on_submit) |handler| context.tell(handler);
                return;
            },
        }
        context.notify();
    }

    fn delete(field: *TextField, context: *Context, motion: Motion) void {
        if (field.data.editor.delete(motion)) field.changed(context);
    }

    pub fn point(field: *TextField, context: *Context, pointed: core.Pointed) void {
        const editor = &field.data.editor;
        switch (pointed.what) {
            .press => editor.press(pointed.offset, pointed.extends),
            .drag => editor.press(pointed.offset, true),
            .double_press => editor.select_word(pointed.offset),
            .triple_press => editor.select_all(),
        }
        context.notify();
    }

    fn marks_of_written(field: *const TextField, is_focused: bool) core.Text.Marks {
        const editor = &field.data.editor;
        const options = &field.data.options;
        var result: core.Text.Marks = .{};
        if (is_focused) result.caret = .{
            // Before the placeholder, which is not there for whoever writes.
            .offset = if (editor.size == 0) 0 else editor.cursor,
            .color = options.caret_color,
        };
        if (editor.selection()) |range| result.selection = .{
            .start = range.start,
            .end = range.end,
            .color = options.selection_color,
        };
        return result;
    }

    pub fn describe(
        field: *const TextField,
        context: *const Context,
        builder: *core.Builder,
    ) !void {
        const editor = &field.data.editor;
        const options = &field.data.options;
        var storage: [line_glyphs_max]u8 = undefined;
        const joined = if (builder.composed(key)) |composed|
            editor.join(composed, &storage)
        else
            null;
        const is_focused = builder.has_focus(key);
        const is_empty = editor.size == 0 and joined == null;
        const marks = if (joined) |some|
            options.marks_of(&some)
        else
            field.marks_of_written(is_focused);
        var element = options.box;
        element.key = key;
        element.clips = true;
        if (is_focused) element.border_color = options.border_focused orelse element.border_color;
        element.text = .{
            .bytes = if (joined) |some|
                some.bytes
            else if (is_empty) options.placeholder else editor.bytes(),
            .style = options.text,
            .marks = &marks,
        };
        element.text.?.style.wraps = false;
        if (is_empty) element.text.?.style.color = options.placeholder_color;
        element.keys = &.{
            .takes_focus = true,
            .on_text = context.on_text(.write),
            .on_point = context.on_point(.point),
            .answers = context.answers(TextAction, TextAction.all, .act),
            .is_private = options.is_private,
        };
        try builder.leaf(element);
    }
};
