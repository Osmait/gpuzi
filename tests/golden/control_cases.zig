//! The controls in a window, with the list of a select open over the choices under it.

const std = @import("std");
const core = @import("core");
const elements = @import("elements");
const files = @import("test_fonts");
const gpu = @import("gpu");
const runtime = @import("runtime");
const scene = @import("scene");
const stdx = @import("stdx");
const text = @import("text");
const Case = @import("glyph_cases.zig").Case;
const cases = @import("cases.zig");

pub const all = [_]Case{
    .{ .name = "controls", .build = controls },
};

pub const theme: elements.Theme = .{
    .text = .{ .size = 10, .line_height = 1, .color = .{ .red = 205, .green = 214, .blue = 244 } },
    .mark = 12,
    .gap = 5,
    .radius = 4,
    .padding = .{ .left = 6, .top = 4, .right = 6, .bottom = 4 },
};

const Window = struct {
    state: struct {
        button: core.Entity(elements.Button),
        check_box: core.Entity(elements.CheckBox),
        switch_: core.Entity(elements.Switch),
        radio: core.Entity(elements.RadioGroup),
        slider: core.Entity(elements.Slider),
        select: core.Entity(elements.Select),
    },

    pub fn describe(
        window: *const Window,
        _: *const core.Context(Window),
        builder: *core.Builder,
    ) !void {
        const state = &window.state;
        try builder.open(.{ .style = .{ .direction = .row, .padding = .all(4), .gap = 8 } });
        try builder.open(.{ .style = .{ .gap = 6, .align_items = .start } });
        try builder.leaf(.{ .view = state.button.view() });
        try builder.leaf(.{ .view = state.check_box.view() });
        try builder.leaf(.{ .view = state.switch_.view() });
        try elements.ProgressBar.add(.{ .done = 0.6, .width = 60, .theme = theme }, builder);
        try builder.leaf(.{ .view = state.slider.view() });
        builder.close();
        try builder.open(.{ .style = .{ .gap = 6, .align_items = .start } });
        try builder.leaf(.{ .view = state.select.view() });
        try builder.leaf(.{ .view = state.radio.view() });
        builder.close();
        builder.close();
    }
};

fn controls(target: *scene.Scene, glyphs: *gpu.Glyphs) !void {
    const gpa = std.heap.page_allocator;
    var nothing: u8 = 0;
    var ui: runtime.Ui = try .init(gpa, .{
        .entities = &.{
            .of(Window, 1),
            .of(elements.Button, 1),
            .of(elements.CheckBox, 1),
            .of(elements.Switch, 1),
            .of(elements.RadioGroup, 1),
            .of(elements.Slider, 1),
            .of(elements.Select, 1),
            .of(elements.SelectList, 1),
        },
        .limits = .{ .nodes = 128, .glyphs = 1_024 },
        .fonts = .{ .source = .{ .context = &nothing, .find = &find, .load = &load } },
    });
    defer ui.deinit(gpa);
    const store = &ui.store;
    const select = try store.create(elements.Select, .{
        .state = .{ .chosen = 1, .highlighted = 2 },
        .data = .{ .options = &.{ "Low", "Mid", "High" }, .width = 70, .theme = theme },
    });
    // Open, as a click would leave it.
    const list = try store.create(elements.SelectList, .{
        .state = .{ .highlighted = 2, .chosen = 1, .pick = select.on_with(.choose, 0) },
        .data = .{ .options = &.{ "Low", "Mid", "High" }, .width = 70, .theme = theme },
    });
    {
        var lease = store.lease(select).?;
        defer lease.release();
        lease.value.state.list = list;
    }
    ui.show(try store.create(Window, .{ .state = .{
        .button = try store.create(elements.Button, .{
            .data = .{ .label = "Save", .theme = theme },
        }),
        .check_box = try store.create(elements.CheckBox, .{
            .state = .{ .on = true },
            .data = .{ .label = "Wifi", .theme = theme },
        }),
        .switch_ = try store.create(elements.Switch, .{
            .state = .{ .on = true },
            .data = .{ .label = "Dark", .theme = theme },
        }),
        .radio = try store.create(elements.RadioGroup, .{
            .state = .{ .chosen = 1 },
            .data = .{ .options = &.{ "One", "Two", "Three" }, .theme = theme },
        }),
        .slider = try store.create(elements.Slider, .{
            .state = .{ .value = 30, .min = 0, .max = 100 },
            .data = .{ .width = 60, .theme = theme },
        }),
        .select = select,
    } }));
    try draw(&ui, target, glyphs);
}

pub fn draw(ui: *runtime.Ui, target: *scene.Scene, glyphs: *gpu.Glyphs) !void {
    return draw_as(ui, .{}, target, glyphs);
}

/// The same in a window that the desktop shows in another way.
pub fn draw_as(
    ui: *runtime.Ui,
    state: stdx.WindowState,
    target: *scene.Scene,
    glyphs: *gpu.Glyphs,
) !void {
    const view = ui.view();
    const wish = try view.draw(view.context, .{
        .time_ns = 0,
        .geometry = .{
            .size = .{ .width = cases.width, .height = cases.height },
            .scale_120 = 120,
            .state = state,
        },
        .glyphs = glyphs,
    }, target);
    if (wish != .rest) return error.LettersMissing;
}

pub fn find(_: *anyopaque, wanted: text.FontSource.Wanted, previous: ?u32) ?u32 {
    return files.find(wanted.code, wanted.is_emoji, previous);
}

pub fn load(_: *anyopaque, candidate: u32) ?text.FontFile {
    return .{ .bytes = files.all[candidate] };
}
