//! An editor of notes: a list of them beside the one that is written, with menus, a menu for each
//! note, words with styles and a title bar of its own. The example opens it, and the checks of
//! phase 8 use it with the keyboard alone, with the mouse alone, and in a reference image (G8.1).
//!
//! The notes live in memory and go away with the window.

const std = @import("std");
const gpuzi = @import("gpuzi");
const IconButton = @import("notes_button.zig").IconButton;
pub const NoteList = @import("notes_list.zig").NoteList;
const style = @import("notes_style.zig");
const Book = @import("notes_book.zig").Book;

pub const size: gpuzi.Size = .{ .width = 860, .height = 560 };
pub const background: gpuzi.Color = .{ .red = 30, .green = 30, .blue = 46 };
const mantle: gpuzi.Color = .{ .red = 24, .green = 24, .blue = 37 };
const line: gpuzi.Color = .{ .red = 49, .green = 50, .blue = 68 };
const quiet: gpuzi.Color = .{ .red = 147, .green = 153, .blue = 178 };
const theme: gpuzi.Theme = .{ .text = .{
    .size = 13,
    .color = .{ .red = 205, .green = 214, .blue = 244 },
} };

/// What the app does, from a menu, a button or the keys.
pub const Command = enum {
    new,
    duplicate,
    delete,
    write,
    close,
    bold,
    italic,
    code,
    struck,
    heading,
    list,
    small,
    medium,
    large,
    full_screen,

    fn choice(command: Command) u32 {
        return @backingInt(command);
    }
};

pub const shortcuts = gpuzi.shortcuts(Command, .{
    .{ "ctrl+n", .new },
    .{ "ctrl+d", .duplicate },
    .{ "ctrl+delete", .delete },
    .{ "ctrl+l", .list },
    .{ "ctrl+w", .close },
    .{ "ctrl+b", .bold },
    .{ "ctrl+i", .italic },
    .{ "ctrl+e", .code },
    .{ "ctrl+t", .heading },
    .{ "f11", .full_screen },
});

fn item(label: []const u8, command: Command, shortcut: []const u8) gpuzi.MenuEntry {
    return .{ .item = .{ .label = label, .choice = command.choice(), .shortcut = shortcut } };
}

const file_entries: []const gpuzi.MenuEntry = &.{
    item("New note", .new, "Ctrl+N"),
    item("Duplicate", .duplicate, "Ctrl+D"),
    .separator,
    item("Delete", .delete, "Ctrl+Del"),
    .separator,
    item("Close", .close, "Ctrl+W"),
};
const format_entries: []const gpuzi.MenuEntry = &.{
    item("Heading", .heading, "Ctrl+T"),
    .separator,
    item("Bold", .bold, "Ctrl+B"),
    item("Italic", .italic, "Ctrl+I"),
    item("Code", .code, "Ctrl+E"),
    item("Struck", .struck, ""),
};
const note_entries: []const gpuzi.MenuEntry = &.{
    item("Write", .write, "Enter"),
    item("Duplicate", .duplicate, "Ctrl+D"),
    .separator,
    item("Delete", .delete, "Ctrl+Del"),
};

const Sizing = struct { label: []const u8, command: Command, points: f32 };
const sizes = [_]Sizing{
    .{ .label = "Small", .command = .small, .points = 13 },
    .{ .label = "Medium", .command = .medium, .points = 15 },
    .{ .label = "Large", .command = .large, .points = 19 },
};

/// The entries have to stay, so there is a menu for each size that may be the chosen one.
const view_menus = menus: {
    var all: [sizes.len][]const gpuzi.MenuEntry = undefined;
    for (&all, 0..) |*menu, chosen| {
        var entries: [sizes.len]gpuzi.MenuEntry = undefined;
        for (&entries, sizes, 0..) |*entry, sizing, index| entry.* = .{ .item = .{
            .label = sizing.label,
            .choice = sizing.command.choice(),
            .is_checked = index == chosen,
        } };
        const kept = entries;
        menu.* = &.{
            .{ .submenu = .{ .label = "Text size", .entries = &kept } },
            .separator,
            item("Full screen", .full_screen, "F11"),
        };
    }
    break :menus all;
};

pub const buttons = [_]struct { command: Command, label: []const u8, svg: []const u8 }{
    .{ .command = .new, .label = "New note", .svg = @embedFile("notes_icons/new.svg") },
    .{ .command = .delete, .label = "Delete", .svg = @embedFile("notes_icons/delete.svg") },
    .{ .command = .heading, .label = "Heading", .svg = @embedFile("notes_icons/heading.svg") },
    .{ .command = .bold, .label = "Bold", .svg = @embedFile("notes_icons/bold.svg") },
    .{ .command = .italic, .label = "Italic", .svg = @embedFile("notes_icons/italic.svg") },
    .{ .command = .code, .label = "Code", .svg = @embedFile("notes_icons/code.svg") },
    .{ .command = .struck, .label = "Struck", .svg = @embedFile("notes_icons/struck.svg") },
};
/// The ones about notes come first, and then those about words.
const buttons_of_notes = 2;

/// How many pieces of a note look different: a bold word is three of them, with its marks. The ones
/// after these look like the rest.
const notes_parts_max = 8_192;

/// How much the editor may hold. Everything is reserved at the start.
pub const Room = struct { notes_max: u32 = 64, note_bytes_max: u32 = 16 << 10 };

pub fn options(room: Room) gpuzi.Ui.Options {
    return .{
        // Made while compiling, so that the list stays after this function.
        .entities = comptime &.{
            .of(Notes, 1),
            .of(NoteList, 1),
            .of(IconButton, buttons.len),
            .of(gpuzi.Tooltip, buttons.len),
            .of(gpuzi.TooltipText, 1),
            .of(gpuzi.MenuButton, 3),
            .of(gpuzi.Menu, 2),
            .of(gpuzi.ContextMenu, 1),
            .of(gpuzi.TitleBar, 1),
            .of(gpuzi.TextArea, 1),
        },
        .limits = .{
            .nodes = 1_024,
            // Beside the note, there are the rows of the list and the menus.
            .text_size = room.note_bytes_max + (32 << 10),
            .glyphs = room.note_bytes_max + (32 << 10),
            .text_parts = notes_parts_max,
            .keys = 128,
        },
        .fonts = .{ .families = style.families },
        .images = .{ .count_max = buttons.len, .drawings_bytes_max = 8 << 10 },
        .shortcuts = shortcuts,
    };
}

pub const Notes = struct {
    const Builder = gpuzi.Builder;
    pub const Context = gpuzi.Context(Notes);

    state: struct {
        title_bar: gpuzi.Entity(gpuzi.TitleBar),
        file: gpuzi.Entity(gpuzi.MenuButton),
        format: gpuzi.Entity(gpuzi.MenuButton),
        view: gpuzi.Entity(gpuzi.MenuButton),
        buttons: [buttons.len]gpuzi.Entity(gpuzi.Tooltip),
        list: gpuzi.Entity(NoteList),
        list_menu: gpuzi.Entity(gpuzi.ContextMenu),
        area: gpuzi.Entity(gpuzi.TextArea),
        /// Of `sizes`.
        chosen_size: u32 = 1,
        is_full_screen: bool = false,
    },
    data: struct { book: *Book, allocator: std.mem.Allocator },

    pub fn deinit(notes: *Notes) void {
        const allocator = notes.data.allocator;
        notes.data.book.deinit(allocator);
        allocator.destroy(notes.data.book);
        notes.* = undefined;
    }

    pub fn snapshot(notes: *const Notes, room: []u8) ?usize {
        return notes.data.book.snapshot(room);
    }

    pub fn restore(notes: *Notes, bytes: []const u8) void {
        notes.data.book.restore(bytes);
    }

    pub fn choose(notes: *Notes, context: *Context, choice: u32) void {
        const command = std.enums.fromInt(Command, choice) orelse return;
        notes.act(context, command);
    }

    pub fn act(notes: *Notes, context: *Context, command: Command) void {
        const book = notes.data.book;
        const area = notes.state.area;
        switch (command) {
            .new => {
                if (!book.add("")) return;
                notes.show_chosen(context);
                context.store.ask_focus(area, gpuzi.TextArea.key);
            },
            .duplicate => if (book.add(book.chosen_text())) notes.show_chosen(context),
            .delete => {
                book.remove_chosen();
                notes.show_chosen(context);
            },
            .write => context.store.ask_focus(area, gpuzi.TextArea.key),
            .list => context.store.ask_focus(notes.state.list, NoteList.list_key),
            .close => context.ask_window(.close),
            .bold => notes.surround(context, "**"),
            .italic => notes.surround(context, "_"),
            .code => notes.surround(context, "`"),
            .struck => notes.surround(context, "~~"),
            .heading => {
                context.store.ask_focus(area, gpuzi.TextArea.key);
                var lease = context.lease(area).?;
                defer lease.release();
                lease.value.act(&lease.context, .start);
                // A full note stays as it is.
                lease.value.insert(&lease.context, "# ") catch return;
            },
            .small, .medium, .large => {
                notes.state.chosen_size = @backingInt(command) - @backingInt(Command.small);
                notes.resize_text(context);
            },
            .full_screen => {
                notes.state.is_full_screen = !notes.state.is_full_screen;
                context.ask_window(.{ .full_screen = notes.state.is_full_screen });
            },
        }
    }

    /// Whoever presses a button goes on writing.
    fn surround(notes: *Notes, context: *Context, mark: []const u8) void {
        context.store.ask_focus(notes.state.area, gpuzi.TextArea.key);
        var area = context.lease(notes.state.area).?;
        defer area.release();
        // A full note stays as it is.
        area.value.surround(&area.context, mark) catch return;
    }

    fn resize_text(notes: *Notes, context: *Context) void {
        {
            var area = context.lease(notes.state.area).?;
            defer area.release();
            area.value.data.options.text.size = sizes[notes.state.chosen_size].points;
            area.context.notify();
        }
        var view = context.lease(notes.state.view).?;
        defer view.release();
        view.value.data.menu.entries = view_menus[notes.state.chosen_size];
    }

    /// Another note was chosen in the list.
    pub fn chosen(notes: *Notes, context: *Context) void {
        notes.show_chosen(context);
    }

    /// The menu of the notes opens over one of them, which is then the chosen one.
    pub fn pressed(notes: *Notes, context: *Context) void {
        const y = context.read(notes.state.list_menu).?.state.y;
        var list = context.lease(notes.state.list).?;
        defer list.release();
        const row = list.value.row_at(&list.context, y) orelse return;
        list.value.choose(&list.context, row);
    }

    fn show_chosen(notes: *Notes, context: *Context) void {
        {
            var area = context.lease(notes.state.area).?;
            defer area.release();
            // Every note was written in the same area, or fits in it.
            area.value.set_text(&area.context, notes.data.book.chosen_text()) catch unreachable;
        }
        {
            var list = context.lease(notes.state.list).?;
            defer list.release();
            list.value.reveal(&list.context);
        }
        context.notify();
    }

    /// The note is another one than it was.
    pub fn written(notes: *Notes, context: *Context) void {
        notes.data.book.write_chosen(context.read(notes.state.area).?.text());
        var list = context.lease(notes.state.list).?;
        defer list.release();
        list.context.notify();
        context.notify();
    }

    pub fn describe(notes: *const Notes, context: *const Context, builder: *Builder) !void {
        const state = &notes.state;
        try builder.open(.{
            .key = 1,
            .keys = &.{ .answers = context.answers(Command, std.enums.values(Command), .act) },
        });
        try builder.leaf(.{ .view = state.title_bar.view(), .style = .{ .shrink = 0 } });
        try notes.describe_tools(builder);
        try builder.open(.{ .style = .{
            .direction = .row,
            .grow = 1,
            .basis = .{ .points = 0 },
            .min_height = .{ .points = 0 },
        } });
        try builder.leaf(.{
            .view = state.list_menu.view(),
            .style = .{ .width = .{ .points = 232 }, .shrink = 0 },
            .fill = mantle,
        });
        try builder.leaf(.{ .view = state.area.view(), .style = .{
            .grow = 1,
            .basis = .{ .points = 0 },
            .min_width = .{ .points = 0 },
        } });
        builder.close();
        try notes.describe_footer(builder);
        builder.close();
    }

    fn describe_tools(notes: *const Notes, builder: *Builder) !void {
        const state = &notes.state;
        try builder.open(.{
            .style = .{
                .direction = .row,
                .align_items = .center,
                .gap = 6,
                .padding = .all(8),
                .shrink = 0,
            },
            .fill = mantle,
            .border_color = line,
            .paint = &.{ .sides = .{ .bottom = 1 } },
        });
        for ([_]gpuzi.Entity(gpuzi.MenuButton){ state.file, state.format, state.view }) |menu| {
            try builder.leaf(.{ .view = menu.view() });
        }
        for (state.buttons, 0..) |button, index| {
            if (index == 0 or index == buttons_of_notes) try builder.leaf(.{
                .style = .{
                    .width = .{ .points = 1 },
                    .height = .{ .points = 18 },
                    .margin = .{ .left = 4, .right = 4 },
                },
                .fill = line,
            });
            try builder.leaf(.{ .view = button.view() });
        }
        builder.close();
    }

    fn describe_footer(notes: *const Notes, builder: *Builder) !void {
        const book = notes.data.book;
        var buffer: [64]u8 = undefined;
        var words: u32 = 0;
        var walk = std.mem.tokenizeAny(u8, book.chosen_text(), " \n");
        while (walk.next()) |_| words += 1;
        try builder.open(.{
            .style = .{
                .direction = .row,
                .justify_content = .space_between,
                .padding = .{ .left = 12, .top = 5, .right = 12, .bottom = 5 },
                .shrink = 0,
            },
            .fill = mantle,
            .border_color = line,
            .paint = &.{ .sides = .{ .top = 1 } },
        });
        for ([_][]const u8{
            std.fmt.bufPrint(&buffer, "{d} notes", .{book.count}) catch unreachable,
            std.fmt.bufPrint(buffer[32..], "{d} words", .{words}) catch unreachable,
        }) |said| try builder.leaf(.{ .text = .{
            .bytes = said,
            .style = .{ .size = 12, .color = quiet, .wraps = false },
        } });
        builder.close();
    }
};

/// The editor with some notes in it, the first one chosen. `ui` frees everything when it ends.
pub fn create(
    ui: *gpuzi.Ui,
    allocator: std.mem.Allocator,
    room: Room,
    given: []const []const u8,
) !gpuzi.Entity(Notes) {
    const store = &ui.store;
    const book = try allocator.create(Book);
    errdefer allocator.destroy(book);
    book.* = try .init(allocator, room.notes_max, room.note_bytes_max);
    errdefer book.deinit(allocator);
    var index = given.len;
    while (index > 0) {
        index -= 1;
        if (!book.add(given[index])) return error.TooManyNotes;
    }
    const list = try store.create(NoteList, .{ .data = .{ .book = book, .theme = theme } });
    const area = try create_area(ui, allocator, room.note_bytes_max);
    var tips: [buttons.len]gpuzi.Entity(gpuzi.Tooltip) = undefined;
    var icons: [buttons.len]gpuzi.Entity(IconButton) = undefined;
    for (buttons, &tips, &icons) |button, *tip, *icon| {
        icon.* = try store.create(IconButton, .{ .data = .{
            .image = try ui.load_image(button.svg),
            .name = button.label,
            .theme = theme,
        } });
        tip.* = try store.create(gpuzi.Tooltip, .{ .data = .{
            .content = icon.view(),
            .text = button.label,
            .theme = theme,
        } });
    }
    const notes = try store.create(Notes, .{
        .state = .{
            .title_bar = try store.create(gpuzi.TitleBar, .{
                .data = .{ .title = "Notes", .theme = theme },
            }),
            .file = try create_menu(ui, "File", file_entries),
            .format = try create_menu(ui, "Format", format_entries),
            .view = try create_menu(ui, "View", view_menus[1]),
            .buttons = tips,
            .list = list,
            .list_menu = try store.create(gpuzi.ContextMenu, .{ .data = .{
                .content = list.view(),
                .menu = .{ .entries = note_entries, .theme = theme },
                .style = .{ .grow = 1 },
            } }),
            .area = area,
        },
        .data = .{ .book = book, .allocator = allocator },
    });
    tie(ui, notes, icons);
    return notes;
}

fn create_menu(
    ui: *gpuzi.Ui,
    label: []const u8,
    entries: []const gpuzi.MenuEntry,
) !gpuzi.Entity(gpuzi.MenuButton) {
    return ui.store.create(gpuzi.MenuButton, .{
        .data = .{ .label = label, .menu = .{ .entries = entries, .theme = theme } },
    });
}

fn create_area(
    ui: *gpuzi.Ui,
    allocator: std.mem.Allocator,
    bytes_max: u32,
) !gpuzi.Entity(gpuzi.TextArea) {
    var made: gpuzi.TextArea = try .init(allocator, .{
        .bytes_max = bytes_max,
        .placeholder = "Write something",
        .text = .{ .size = sizes[1].points, .line_height = 1.5, .color = theme.text.color },
        .placeholder_color = quiet,
        .caret_color = theme.accent,
        .parts_of = &style.parts_of,
        .parts_max = notes_parts_max,
        .box = .{
            .style = .{
                .grow = 1,
                .basis = .{ .points = 0 },
                .min_height = .{ .points = 0 },
                .padding = .{ .left = 28, .top = 20, .right = 28, .bottom = 20 },
            },
            .scroll = &.{ .thumb = theme.border },
        },
    });
    return ui.store.create(gpuzi.TextArea, made) catch |failure| {
        made.deinit();
        return failure;
    };
}

/// The parts hear from each other through the notes.
fn tie(
    ui: *gpuzi.Ui,
    notes: gpuzi.Entity(Notes),
    icons: [buttons.len]gpuzi.Entity(IconButton),
) void {
    const store = &ui.store;
    const state = store.read(notes).?.state;
    inline for (.{ state.file, state.format, state.view, state.list_menu }) |opener| {
        var lease = store.lease(opener).?;
        defer lease.release();
        lease.value.state.on_choose = notes.on_with(.choose, 0);
    }
    for (icons, buttons) |icon, button| {
        var lease = store.lease(icon).?;
        defer lease.release();
        lease.value.state.on_press = notes.on_with(.choose, button.command.choice());
    }
    var list_menu = store.lease(state.list_menu).?;
    list_menu.value.state.on_press = notes.on(.pressed);
    list_menu.release();
    var list = store.lease(state.list).?;
    list.value.state.on_choose = notes.on(.chosen);
    list.value.state.on_open = notes.on_with(.choose, Command.write.choice());
    list.release();
    var area = store.lease(state.area).?;
    defer area.release();
    area.value.state.on_change = notes.on(.written);
    const book = store.read(notes).?.data.book;
    area.value.set_text(&area.context, book.chosen_text()) catch unreachable;
}
