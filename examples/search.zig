//! A search tool over 3,000 records, for the keyboard. One of the two programs that prove version
//! 0.1 (PLAN.md).
//!
//! search [--validation]
//! search --record FILE
//! search --replay FILE
//! search --check FONT
//!
//! With `--record` the file gets all that was done, also what was written, for `--replay` to do it
//! again. With `--check` it opens no window: a script uses it only with keys, and looks at what is
//! shown.

const std = @import("std");
const gpuzi = @import("gpuzi");
const Records = @import("search_records.zig").Records;
const check = @import("search_check.zig").check;
const recording_bytes_max = @import("search_replay.zig").bytes_max;
const replay = @import("search_replay.zig").replay;

pub const records_count = 3_000;
pub const row_height = 34;
/// What one press of page down passes.
pub const page_rows = 10;

const base: gpuzi.Color = .{ .red = 30, .green = 30, .blue = 46 };
const mantle: gpuzi.Color = .{ .red = 24, .green = 24, .blue = 37 };
const surface: gpuzi.Color = .{ .red = 69, .green = 71, .blue = 90 };
const ink: gpuzi.Color = .{ .red = 205, .green = 214, .blue = 244 };
const quiet: gpuzi.Color = .{ .red = 147, .green = 153, .blue = 178 };
pub const accent: gpuzi.Color = .{ .red = 137, .green = 180, .blue = 250 };
/// Behind the row that is chosen. Nothing else has this color.
pub const chosen_fill: gpuzi.Color = .{ .red = 49, .green = 50, .blue = 68 };

pub const Action = enum { down, up, page_down, page_up, first, last, clear };

pub const shortcuts = gpuzi.shortcuts(Action, .{
    .{ "down", .down },
    .{ "up", .up },
    .{ "ctrl+n", .down },
    .{ "ctrl+p", .up },
    .{ "page_down", .page_down },
    .{ "page_up", .page_up },
    .{ "ctrl+home", .first },
    .{ "ctrl+end", .last },
    .{ "escape", .clear },
});

pub const Search = struct {
    const Builder = gpuzi.Builder;
    pub const Context = gpuzi.Context(Search);

    const window_key = 1;
    const list_key = 2;

    state: struct {
        field: gpuzi.Entity(gpuzi.TextField),
        /// Among the ones that match.
        selected: u32 = 0,
        matches_count: u32 = records_count,
        /// The record that was opened last.
        opened: ?u32 = null,
    },
    data: struct { records: *const Records, matches: *[records_count]u32 },

    pub fn deinit(_: *Search) void {
        // What it points to belongs to `main`, which outlives it.
    }

    /// The text of the field is another one.
    pub fn filter(search: *Search, context: *Context) void {
        const wanted = context.read(search.state.field).?.text();
        var count: u32 = 0;
        for (0..records_count) |record| {
            if (!search.data.records.matches(@intCast(record), wanted)) continue;
            search.data.matches[count] = @intCast(record);
            count += 1;
        }
        search.state.matches_count = count;
        search.select(context, 0);
    }

    pub fn act(search: *Search, context: *Context, action: Action) void {
        const last = search.state.matches_count -| 1;
        const selected = search.state.selected;
        switch (action) {
            .down => search.select(context, @min(selected + 1, last)),
            .up => search.select(context, selected -| 1),
            .page_down => search.select(context, @min(selected + page_rows, last)),
            .page_up => search.select(context, selected -| page_rows),
            .first => search.select(context, 0),
            .last => search.select(context, last),
            .clear => {
                var lease = context.lease(search.state.field).?;
                lease.value.set_text(&lease.context, "") catch unreachable;
                lease.release();
                search.filter(context);
            },
        }
    }

    fn select(search: *Search, context: *Context, row: u32) void {
        search.state.selected = row;
        context.reveal_row(list_key, row);
        context.notify();
    }

    pub fn open(search: *Search, context: *Context) void {
        search.state.opened = search.selected_record() orelse return;
        context.notify();
    }

    pub fn press_row(search: *Search, context: *Context, row: u32) void {
        // The list may be shorter than the one that was pressed.
        if (row >= search.state.matches_count) return;
        search.select(context, row);
        search.open(context);
    }

    pub fn selected_record(search: *const Search) ?u32 {
        if (search.state.matches_count == 0) return null;
        return search.data.matches[search.state.selected];
    }

    pub fn describe(search: *const Search, context: *const Context, builder: *Builder) !void {
        try builder.open(.{
            .key = window_key,
            .style = .{ .padding = .all(16), .gap = 12 },
            .keys = &.{ .answers = context.answers(Action, std.enums.values(Action), .act) },
        });
        try builder.leaf(.{ .view = search.state.field.view(), .style = .{ .shrink = 0 } });
        try search.describe_list(context, builder);
        try search.describe_footer(builder);
        builder.close();
    }

    fn describe_list(search: *const Search, context: *const Context, builder: *Builder) !void {
        const rows = try builder.open_rows(.{
            .key = list_key,
            .style = .{ .grow = 1, .basis = .{ .points = 0 }, .min_height = .{ .points = 0 } },
            .fill = mantle,
            .radius = 10,
            .scroll = &.{ .thumb = surface },
        }, .{ .count = search.state.matches_count, .row_height = row_height });
        for (rows.first..rows.end) |index| {
            const row: u32 = @intCast(index);
            const record = search.data.matches[row];
            const is_selected = row == search.state.selected;
            try builder.open(.{
                // Of the record, so its text is kept when the list changes.
                .key = record + 1,
                .style = .{
                    .direction = .row,
                    .height = .{ .points = row_height },
                    .padding = .{ .left = 14, .right = 14 },
                    .gap = 12,
                    .align_items = .center,
                },
                .fill = if (is_selected) chosen_fill else .transparent,
                .on_click = context.on_with(.press_row, row),
            });
            try builder.say(.{ .role = .list_item, .states = .{ .is_chosen = is_selected } });
            try builder.leaf(write(search.data.records.name(record), 14, ink));
            try builder.leaf(.{ .style = .{ .grow = 1 } });
            try builder.leaf(write(search.data.records.kind(record), 12, quiet));
            builder.close();
        }
        builder.close();
    }

    fn describe_footer(search: *const Search, builder: *Builder) !void {
        var buffer: [128]u8 = undefined;
        const count = search.state.matches_count;
        try builder.open(.{ .style = .{ .direction = .row, .shrink = 0, .gap = 12 } });
        const found = std.fmt.bufPrint(&buffer, "{d} of {d}", .{ count, records_count }) catch
            unreachable;
        try builder.leaf(write(found, 12, quiet));
        try builder.leaf(.{ .style = .{ .grow = 1 } });
        const opened = if (search.state.opened) |record|
            std.fmt.bufPrint(&buffer, "Opened {s}", .{search.data.records.name(record)}) catch
                unreachable
        else
            "Enter opens, Esc clears";
        try builder.leaf(write(opened, 12, if (search.state.opened == null) quiet else accent));
        builder.close();
    }

    fn write(text: []const u8, size: f32, color: gpuzi.Color) gpuzi.Element {
        return .{
            .style = .{ .shrink = 0 },
            .text = .{
                .bytes = text,
                .style = .{ .size = size, .color = color, .wraps = false },
            },
        };
    }
};

/// The interface and what it needs, which has to stay in its place.
pub const Tool = struct {
    ui: gpuzi.Ui,
    records: Records,
    matches: [records_count]u32,
    search: gpuzi.Entity(Search),
    field: gpuzi.Entity(gpuzi.TextField),

    pub fn init(tool: *Tool, gpa: std.mem.Allocator, fonts: gpuzi.FontOptions) !void {
        tool.ui = try .init(gpa, .{
            .entities = &.{ .of(Search, 1), .of(gpuzi.TextField, 1) },
            .fonts = fonts,
            .shortcuts = shortcuts,
        });
        errdefer tool.ui.deinit(gpa);
        tool.records = .init();
        for (&tool.matches, 0..) |*match, record| match.* = @intCast(record);
        var made: gpuzi.TextField = try .init(gpa, .{
            .bytes_max = 256,
            .placeholder = "Search 3,000 records",
            .text = .{ .size = 16, .color = ink },
            .placeholder_color = quiet,
            .caret_color = accent,
            .box = .{
                .style = .{ .padding = .{ .left = 14, .top = 10, .right = 14, .bottom = 10 } },
                .fill = mantle,
                .radius = 10,
                .border_width = 1,
                .border_color = surface,
            },
            .border_focused = accent,
        });
        const store = &tool.ui.store;
        tool.field = store.create(gpuzi.TextField, made) catch |failure| {
            made.deinit();
            return failure;
        };
        tool.search = try store.create(Search, .{
            .state = .{ .field = tool.field },
            .data = .{ .records = &tool.records, .matches = &tool.matches },
        });
        {
            var lease = store.lease(tool.field).?;
            defer lease.release();
            lease.value.state.on_change = tool.search.on(.filter);
            lease.value.state.on_submit = tool.search.on(.open);
        }
        tool.ui.show(tool.search);
        store.ask_focus(tool.field, gpuzi.TextField.key);
    }

    pub fn deinit(tool: *Tool, gpa: std.mem.Allocator) void {
        tool.ui.deinit(gpa);
    }
};

pub fn main(init: std.process.Init) !void {
    const words = try init.minimal.args.toSlice(init.arena.allocator());
    const first = if (words.len > 1) words[1] else "";
    if (std.mem.eql(u8, first, "--check")) {
        if (words.len != 3) return error.NoFont;
        return check(init, words[2]);
    }
    const records = std.mem.eql(u8, first, "--record");
    const replays = std.mem.eql(u8, first, "--replay");
    if ((records or replays) and words.len != 3) return error.NoFile;
    if (replays) return replay(init, words[2]);
    const validation = std.mem.eql(u8, first, "--validation");
    if (words.len > 1 and !validation and !records) return error.UnknownFlag;
    var recording: gpuzi.Recording = try .init(init.arena.allocator(), recording_bytes_max);
    const tool = try init.arena.allocator().create(Tool);
    try tool.init(init.gpa, .{});
    defer tool.deinit(init.gpa);
    var complaints: u32 = 0;
    var app: gpuzi.App = undefined;
    try app.init(init.gpa, .{
        .title = "gpuzi search",
        .app_id = "dev.gpuzi.search",
        .size = .{ .width = 640, .height = 520 },
        .background = base,
        .validation = validation,
        .complaints = &complaints,
        .recording = if (records) &recording else null,
    });
    const result = app.run(tool.ui.view());
    app.deinit();
    // Also when it ended badly, which is when somebody wants it.
    if (records) try std.Io.Dir.cwd().writeFile(init.io, .{
        .sub_path = words[2],
        .data = recording.contents(),
    });
    try result;
    if (complaints > 0) return error.ValidationComplained;
}
