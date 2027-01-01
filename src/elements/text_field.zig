//! Where a person writes: a field of one line, or an area of many that wrap and scroll. Each is an
//! entity with its own view, so a letter only describes and shapes it again. Both share the same
//! editor, undo, input methods and selection.
//!
//! They answer to the actions of `TextAction`, which `shortcuts` and `area_shortcuts` give the
//! usual keys. An app that wants other ones gives its own list for the same actions.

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
    /// The ends of the line, up to its breaks, however many rows it takes.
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
    /// Up to the start and the end of the line, as `start` and `end`.
    delete_start,
    delete_end,
    /// The ends of the row that the caret is in, as it is seen: a line that wraps has several. An
    /// area is answered after the function of the app ends, as with `AreaAction.up`, because only
    /// the frame knows the rows. So nothing that counts on them can follow in the same function. A
    /// field has one row, and does them at once.
    row_start,
    row_end,
    select_row_start,
    select_row_end,
    /// Up to the start of that row, also later in an area.
    delete_row_start,
    copy,
    cut,
    paste,
    undo,
    redo,
    submit,

    const all = std.enums.values(TextAction);
    /// An area leaves `enter` to its box, which starts a line with it.
    const all_but_submit = all[0 .. all.len - 1];

    comptime {
        assert(all[all.len - 1] == .submit);
    }
};

/// What only an area does. Its box answers them, around the text that answers `TextAction`.
pub const AreaAction = enum {
    up,
    down,
    select_up,
    select_down,
    /// The start and the end of all of it, where `start` and `end` are of a line.
    text_start,
    text_end,
    select_text_start,
    select_text_end,
    new_line,
    submit,
    /// As many rows as are seen, but for one, so that whoever reads knows where they were.
    page_up,
    page_down,
    select_page_up,
    select_page_down,

    const all = std.enums.values(AreaAction);

    fn goes_by_rows(action: AreaAction) bool {
        return switch (action) {
            .up, .down, .page_up, .page_down => true,
            else => action.extends(),
        };
    }

    /// Whether what is selected grows up to there.
    fn extends(action: AreaAction) bool {
        return switch (action) {
            .select_up, .select_down, .select_page_up, .select_page_down => true,
            else => false,
        };
    }
};

pub const shortcuts = core.shortcuts(TextAction, .{
    .{ "left", .left },
    .{ "right", .right },
    .{ "ctrl+left", .word_left },
    .{ "ctrl+right", .word_right },
    .{ "home", .row_start },
    .{ "end", .row_end },
    .{ "shift+left", .select_left },
    .{ "shift+right", .select_right },
    .{ "ctrl+shift+left", .select_word_left },
    .{ "ctrl+shift+right", .select_word_right },
    .{ "shift+home", .select_row_start },
    .{ "shift+end", .select_row_end },
    .{ "primary+a", .select_all },
    .{ "backspace", .delete_left },
    .{ "shift+backspace", .delete_left },
    .{ "delete", .delete_right },
    .{ "ctrl+backspace", .delete_word_left },
    .{ "ctrl+delete", .delete_word_right },
    .{ "primary+c", .copy },
    .{ "ctrl+insert", .copy },
    .{ "primary+x", .cut },
    .{ "shift+delete", .cut },
    .{ "primary+v", .paste },
    .{ "shift+insert", .paste },
    .{ "primary+z", .undo },
    .{ "primary+shift+z", .redo },
    .{ "ctrl+y", .redo },
    .{ "enter", .submit },
});

/// Those of an area beyond the ones of a field, which it also uses. `enter` starts a line and
/// `ctrl+enter` submits.
pub const area_shortcuts = core.shortcuts(AreaAction, .{
    .{ "up", .up },
    .{ "down", .down },
    .{ "shift+up", .select_up },
    .{ "shift+down", .select_down },
    .{ "page_up", .page_up },
    .{ "page_down", .page_down },
    .{ "shift+page_up", .select_page_up },
    .{ "shift+page_down", .select_page_down },
    .{ "ctrl+home", .text_start },
    .{ "ctrl+end", .text_end },
    .{ "ctrl+shift+home", .select_text_start },
    .{ "ctrl+shift+end", .select_text_end },
    .{ "enter", .new_line },
    .{ "shift+enter", .new_line },
    .{ "ctrl+enter", .submit },
});

/// One line, which moves to show its caret.
pub const TextField = Writable(false);

/// Lines that wrap at its width, in a box that scrolls to show the caret. Its size is the one of
/// `Options.box`.
pub const TextArea = Writable(true);

fn Writable(comptime has_lines: bool) type {
    return struct {
        const Self = @This();

        pub const Context = core.Context(Self);

        state: struct {
            /// Run after the text changed, and after `enter`.
            on_change: ?core.Handler = null,
            on_submit: ?core.Handler = null,
            /// Run when what was written or pasted does not fit in `Options.bytes_max`. All of it
            /// was left out.
            on_too_long: ?core.Handler = null,
        } = .{},
        data: Data,

        const Data = struct {
            allocator: std.mem.Allocator,
            editor: Editor,
            options: Options,
            /// Where the text is joined with what an input method composes.
            joining: []u8,
            /// Where `Options.parts_of` writes.
            parts: []core.Text.Part,
            /// Whether the caret is where the last move by rows left it, so that the next one goes
            /// on in the same column.
            column: enum { none, asked, kept } = .none,
        };

        /// The key of the element that is written, for `ask_focus`.
        pub const key = 1;
        /// Of the box of an area, which scrolls.
        pub const box_key = 2;
        /// What the frame says with the start of a row when all up to it goes away.
        const erases_tag = 1;

        pub const Options = struct {
            /// How long the text may be. A field has to fit in one line of `text`.
            bytes_max: u32 = if (has_lines) 64 << 10 else 4 << 10,
            /// Shown while nothing is written. It has to stay.
            placeholder: []const u8 = "",
            /// What is written there, for who does not see what is around it. The placeholder, if
            /// it is empty. It has to stay.
            name: []const u8 = "",
            text: core.Text.Style = .{},
            placeholder_color: scene.Color = .{ .red = 128, .green = 128, .blue = 128 },
            caret_color: scene.Color = .{ .red = 0, .green = 0, .blue = 0 },
            selection_color: scene.Color = .{ .red = 120, .green = 160, .blue = 255, .alpha = 110 },
            /// Its box. What it points to, such as its `scroll`, has to stay too. With
            /// `border_focused` it shows that it has the focus.
            box: core.Element = .{},
            border_focused: ?scene.Color = null,
            /// Says what looks different in what is written, such as the words between two
            /// marks, each time that it is shown. It writes in the room that it gets, which is
            /// of `parts_max`, and gives back what it wrote. A click only moves the cursor, so
            /// the parts have no handler.
            parts_of: ?*const fn (
                bytes: []const u8,
                room: []core.Text.Part,
            ) []const core.Text.Part = null,
            parts_max: u32 = 0,
            /// What is written is left out of recordings. It is still shown.
            is_private: bool = false,

            /// For what an input method is composing: underlined, with the part that is being
            /// chosen as if it were selected.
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
                    .breaks_words = true,
                };
            }
        };

        /// Reserves all that it will ever need.
        pub fn init(
            allocator: std.mem.Allocator,
            options: Options,
        ) std.mem.Allocator.Error!Self {
            assert(options.bytes_max > 0);
            assert(has_lines or options.bytes_max <= line_glyphs_max);
            assert(options.box.text == null);
            assert(options.box.view == null);
            const room = try stdx.reserve(allocator, u8, options.bytes_max);
            errdefer stdx.release(allocator, room);
            const joining = try stdx.reserve(allocator, u8, options.bytes_max);
            errdefer stdx.release(allocator, joining);
            const parts = try stdx.reserve(allocator, core.Text.Part, options.parts_max);
            errdefer stdx.release(allocator, parts);
            return .{ .data = .{
                .allocator = allocator,
                .editor = .{
                    .room = room,
                    .history = try .init(allocator, options.bytes_max),
                    .has_lines = has_lines,
                },
                .options = options,
                .joining = joining,
                .parts = parts,
            } };
        }

        pub fn deinit(field: *Self) void {
            field.data.editor.history.deinit(field.data.allocator);
            stdx.release(field.data.allocator, field.data.parts);
            stdx.release(field.data.allocator, field.data.joining);
            stdx.release(field.data.allocator, field.data.editor.room);
            field.* = undefined;
        }

        const Kept = extern struct {
            /// Of what can be undone.
            revision: u64,
            size: u32,
            cursor: u32,
            anchor: u32,
            _: u32 = 0,
        };

        /// What is written and what is selected, to go back to it.
        pub fn snapshot(field: *const Self, room: []u8) ?usize {
            const editor = &field.data.editor;
            const kept: Kept = .{
                .revision = editor.history.revision,
                .size = editor.size,
                .cursor = editor.cursor,
                .anchor = editor.anchor,
            };
            const size = @sizeOf(Kept) + editor.size;
            if (room.len < size) return null;
            @memcpy(room[0..@sizeOf(Kept)], std.mem.asBytes(&kept));
            @memcpy(room[@sizeOf(Kept)..size], editor.bytes());
            return size;
        }

        /// What undo knows is about another moment, so it starts again with the next change, unless
        /// the field comes back to the last one before that.
        pub fn restore(field: *Self, given: []const u8) void {
            const editor = &field.data.editor;
            const kept = std.mem.bytesToValue(Kept, given[0..@sizeOf(Kept)]);
            const written = given[@sizeOf(Kept)..][0..kept.size];
            if (!std.mem.eql(u8, written, editor.bytes())) {
                @memcpy(editor.room[0..written.len], written);
                editor.size = kept.size;
                // It is of another field, which counts on its own.
                if (editor.history.revision == kept.revision) editor.history.clear();
            }
            editor.history.revision = kept.revision;
            editor.cursor = kept.cursor;
            editor.anchor = kept.anchor;
            editor.hold = .{};
            field.data.column = .none;
        }

        /// What is written. It stays until the field changes.
        pub fn text(field: *const Self) []const u8 {
            return field.data.editor.bytes();
        }

        /// Writes something else, with the cursor at its end, and tells nobody. What was written
        /// before cannot be brought back with undo, because it may be about another thing.
        pub fn set_text(field: *Self, context: *Context, given: []const u8) error{TooLong}!void {
            const editor = &field.data.editor;
            // It writes in the memory that the copy is of.
            editor.history.close();
            const before = editor.*;
            editor.select_all();
            editor.insert(given) catch |failure| {
                editor.* = before;
                return failure;
            };
            editor.history.clear();
            field.data.column = .none;
            context.notify();
        }

        pub fn write(field: *Self, context: *Context, typed: core.Typed) void {
            var storage: [core.Typed.size_max]u8 = undefined;
            field.insert(context, typed.slice(&storage)) catch return field.refuse(context);
        }

        /// What a key or an input method wrote, whole. Half of it would be another text.
        pub fn hear_written(field: *Self, context: *Context, typed: core.Typed) void {
            const is_step = typed == core.Typed.by_input_method;
            if (is_step) field.data.editor.history.close();
            field.insert(context, context.told()) catch return field.refuse(context);
            if (is_step) field.data.editor.history.close();
        }

        /// What the clipboard had, if it had a text.
        pub fn pasted(field: *Self, context: *Context, answer: core.PasteAnswer) void {
            if (answer == .too_long) return field.refuse(context);
            if (answer != .pasted) return;
            field.data.editor.history.close();
            field.insert(context, context.told()) catch return field.refuse(context);
            field.data.editor.history.close();
        }

        /// Puts something around what is selected, which stays selected, or takes it away when it
        /// is there already. One undo brings back what there was.
        pub fn surround(
            field: *Self,
            context: *Context,
            given: []const u8,
        ) error{TooLong}!void {
            const editor = &field.data.editor;
            const written = editor.bytes();
            const cursor: Editor.Range = .{ .start = editor.cursor, .end = editor.cursor };
            const range = editor.selection() orelse cursor;
            const size = range.end - range.start;
            const joining = field.data.joining;
            const mark = editor.cleaned(given, joining) orelse return error.TooLong;
            if (mark.len == 0) return;
            const width: u32 = @intCast(mark.len);
            var start = range.start;
            const is_backward = editor.cursor < editor.anchor;
            editor.history.close();
            const is_there = std.mem.endsWith(u8, written[0..range.start], mark) and
                std.mem.startsWith(u8, written[range.end..], mark);
            if (is_there) {
                start -= width;
                @memcpy(joining[0..size], written[range.start..range.end]);
                // It is shorter than what it takes the place of.
                editor.replace(
                    .{ .start = start, .end = range.end + width },
                    joining[0..size],
                ) catch unreachable;
            } else {
                if (editor.size + 2 * width > editor.room.len) return error.TooLong;
                const joined = joining[0 .. size + 2 * width];
                @memcpy(joined[width..][0..size], written[range.start..range.end]);
                @memcpy(joined[width + size ..], mark);
                try editor.insert(joined);
                start += width;
            }
            const end = start + size;
            editor.press(if (is_backward) end else start, false);
            editor.press(if (is_backward) start else end, true);
            editor.history.keep_selection(editor.cursor, editor.anchor);
            field.changed(context);
        }

        /// As if it were written: where the cursor is, instead of what is selected. A text that
        /// does not fit is left out whole.
        pub fn insert(field: *Self, context: *Context, given: []const u8) error{TooLong}!void {
            // What is selected stays when there is nothing to put in its place.
            if (field.data.editor.leaves_nothing(given)) return;
            try field.data.editor.insert(given);
            field.changed(context);
        }

        fn refuse(field: *const Self, context: *Context) void {
            if (field.state.on_too_long) |handler| context.tell(handler);
        }

        fn changed(field: *Self, context: *Context) void {
            field.data.column = .none;
            context.notify();
            if (field.state.on_change) |handler| context.tell(handler);
        }

        pub fn act(field: *Self, context: *Context, action: TextAction) void {
            const editor = &field.data.editor;
            // To copy moves nothing.
            if (action != .copy) field.data.column = .none;
            switch (action) {
                .left => editor.move(.left, false),
                .right => editor.move(.right, false),
                .word_left => editor.move(.word_left, false),
                .word_right => editor.move(.word_right, false),
                .start => editor.move(if (has_lines) .line_start else .start, false),
                .end => editor.move(if (has_lines) .line_end else .end, false),
                .row_start => return field.go_to_edge(context, .start, .moves),
                .row_end => return field.go_to_edge(context, .end, .moves),
                .select_left => editor.move(.left, true),
                .select_right => editor.move(.right, true),
                .select_word_left => editor.move(.word_left, true),
                .select_word_right => editor.move(.word_right, true),
                .select_start => editor.move(if (has_lines) .line_start else .start, true),
                .select_end => editor.move(if (has_lines) .line_end else .end, true),
                .select_row_start => return field.go_to_edge(context, .start, .selects),
                .select_row_end => return field.go_to_edge(context, .end, .selects),
                .select_all => editor.select_all(),
                .delete_left => return field.delete(context, .left),
                .delete_right => return field.delete(context, .right),
                .delete_word_left => return field.delete(context, .word_left),
                .delete_word_right => return field.delete(context, .word_right),
                .delete_start => return field.delete(context, .line_start),
                .delete_row_start => {
                    // What is selected goes away as it is, wherever the row starts.
                    const by_rows = has_lines and editor.selection() == null;
                    if (!by_rows) return field.delete(context, .line_start);
                    return field.go_to_edge(context, .start, .erases);
                },
                .delete_end => return field.delete(context, .line_end),
                .copy => return context.copy(editor.selected()),
                .cut => {
                    if (editor.selection() == null) return;
                    // Or the text would be nowhere.
                    if (!context.try_copy(editor.selected())) return;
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

        pub fn act_area(field: *Self, context: *Context, action: AreaAction) void {
            // A field has no box that answers them.
            if (!has_lines) return;
            const editor = &field.data.editor;
            if (!action.goes_by_rows()) field.data.column = .none;
            switch (action) {
                .text_start => editor.move(.start, false),
                .text_end => editor.move(.end, false),
                .select_text_start => editor.move(.start, true),
                .select_text_end => editor.move(.end, true),
                .up, .select_up => return field.move_rows(context, action, -1),
                .down, .select_down => return field.move_rows(context, action, 1),
                .page_up, .select_page_up => {
                    return field.move_rows(context, action, -field.page_rows(context));
                },
                .page_down, .select_page_down => {
                    return field.move_rows(context, action, field.page_rows(context));
                },
                // A full field stays as it is, as when a letter does not fit.
                .new_line => return field.insert(context, "\n") catch field.refuse(context),
                .submit => {
                    if (field.state.on_submit) |handler| context.tell(handler);
                    return;
                },
            }
            context.notify();
        }

        /// A field has one row, and the ends of those of an area are known to the frame.
        fn go_to_edge(
            field: *Self,
            context: *Context,
            to: core.RowTarget,
            does: enum { moves, selects, erases },
        ) void {
            const extends = does != .moves;
            const editor = &field.data.editor;
            if (has_lines) {
                editor.history.close();
                return context.move_rows(key, .{
                    .to = to,
                    .extends = extends,
                    .from = editor.cursor,
                    .bytes = editor.bytes(),
                    .tag = if (does == .erases) erases_tag else null,
                });
            }
            editor.move(if (to == .start) .start else .end, extends);
            context.notify();
        }

        /// Where the rows are is known to the frame, which answers through `point`.
        fn move_rows(field: *Self, context: *Context, action: AreaAction, rows: i32) void {
            const editor = &field.data.editor;
            editor.history.close();
            context.move_rows(key, .{
                .rows = rows,
                .extends = action.extends(),
                .from = editor.cursor,
                .bytes = editor.bytes(),
                .is_new_column = field.data.column == .none,
            });
            field.data.column = .asked;
        }

        /// One less than the box shows, and at least one.
        fn page_rows(field: *const Self, context: *const Context) i32 {
            const options = &field.data.options;
            const row_height = options.text.size * options.text.line_height;
            const size = context.size_of(box_key) orelse return 1;
            const around = options.box.style.padding;
            // More than any screen has.
            const rows_max = 10_000;
            const rows = (size[1] - around.top - around.bottom) / row_height;
            if (!(rows > 2)) return 1;
            return @intFromFloat(@min(rows, rows_max) - 1);
        }

        fn delete(field: *Self, context: *Context, motion: Motion) void {
            if (field.data.editor.delete(motion)) field.changed(context);
        }

        pub fn point(field: *Self, context: *Context, pointed: core.Pointed) void {
            const editor = &field.data.editor;
            // The rows answer as a press does, and any other is of the pointer.
            const is_of_rows = field.data.column == .asked and pointed.what == .press;
            field.data.column = if (is_of_rows) .kept else .none;
            if (pointed.tag == erases_tag) {
                editor.press(pointed.offset, true);
                // At the start already there is nothing to take away.
                return if (editor.selection() != null) field.delete(context, .left);
            }
            switch (pointed.what) {
                .press => editor.press(pointed.offset, pointed.extends),
                .drag => editor.drag(pointed.offset),
                .double_press => editor.select_word(pointed.offset),
                .triple_press => editor.select_line(pointed.offset),
            }
            context.notify();
        }

        fn marks_of_written(field: *const Self, is_focused: bool) core.Text.Marks {
            const editor = &field.data.editor;
            const options = &field.data.options;
            // Whoever writes a long word has to see it, and the caret.
            var result: core.Text.Marks = .{ .breaks_words = true, .keeps_line = true };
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

        fn access(field: *const Self, is_empty: bool) core.Access {
            const options = &field.data.options;
            return .{
                .role = if (has_lines) .text_area else .text_field,
                .name = if (options.name.len > 0) options.name else options.placeholder,
                .states = .{ .is_empty = is_empty },
            };
        }

        /// What takes the focus and hears the mouse, without the text yet.
        fn box_of_text(field: *const Self, border: ?scene.Color) core.Element {
            const box = &field.data.options.box;
            // It covers all of the area, also the space around the text, so that a press there or
            // below the last line is in it. The area keeps that space around the caret too.
            const around = box.style.padding;
            if (has_lines) return .{
                .key = key,
                .style = .{
                    .grow = 1,
                    .shrink = 0,
                    .padding = around,
                    .margin = .{
                        .left = -around.left,
                        .top = -around.top,
                        .right = -around.right,
                        .bottom = -around.bottom,
                    },
                },
            };
            var element = box.*;
            element.key = key;
            element.clips = true;
            element.border_color = border orelse element.border_color;
            return element;
        }

        pub fn describe(
            field: *const Self,
            context: *const Context,
            builder: *core.Builder,
        ) !void {
            const editor = &field.data.editor;
            const options = &field.data.options;
            const joined = if (builder.composed(key)) |composed|
                editor.join(composed, field.data.joining)
            else
                null;
            const is_focused = builder.has_focus(key);
            const is_empty = editor.size == 0 and joined == null;
            const marks = if (joined) |some|
                options.marks_of(&some)
            else
                field.marks_of_written(is_focused);
            const border = if (is_focused) options.border_focused else null;
            var element = field.box_of_text(border);
            element.text = .{
                .bytes = if (joined) |some|
                    some.bytes
                else if (is_empty) options.placeholder else editor.bytes(),
                .style = options.text,
                .marks = &marks,
            };
            element.text.?.style.wraps = has_lines;
            if (is_empty) {
                element.text.?.style.color = options.placeholder_color;
            } else if (options.parts_of) |parts_of| {
                element.text.?.parts = parts_of(element.text.?.bytes, field.data.parts);
            }
            // After a line break at the end the caret goes to a row with nothing yet, which a
            // text does not measure. The area keeps room for it, so that it can be scrolled to.
            const shown = element.text.?.bytes;
            if (has_lines and shown.len > 0 and shown[shown.len - 1] == '\n') {
                element.style.padding.bottom += options.text.size * options.text.line_height;
            }
            element.keys = &.{
                .takes_focus = true,
                .on_text = context.on(.hear_written),
                .takes_whole = true,
                .on_point = context.on(.point),
                .answers = if (has_lines)
                    context.answers(TextAction, TextAction.all_but_submit, .act)
                else
                    context.answers(TextAction, TextAction.all, .act),
                .is_private = options.is_private,
            };
            if (!has_lines) {
                try builder.leaf(element);
                return builder.say(field.access(is_empty));
            }
            var box = options.box;
            box.key = box_key;
            box.scroll = box.scroll orelse &.{};
            box.border_color = border orelse box.border_color;
            box.keys = &.{ .answers = context.answers(AreaAction, AreaAction.all, .act_area) };
            try builder.open(box);
            try builder.leaf(element);
            try builder.say(field.access(is_empty));
            builder.close();
        }
    };
}
