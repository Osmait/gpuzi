//! Every control in one window, in two columns: what is pressed and chosen on the left, and what
//! is written and drawn on the right. The example opens it, and the checks of phase 6 use it with
//! the keyboard alone, with the mouse alone, and in a reference image (G6.1).

const std = @import("std");
const gpuzi = @import("gpuzi");

pub const size: gpuzi.Size = .{ .width = 460, .height = 380 };
pub const background: gpuzi.Color = .{ .red = 17, .green = 17, .blue = 27 };
const quiet: gpuzi.Color = .{ .red = 147, .green = 153, .blue = 178 };
const text_color: gpuzi.Color = .{ .red = 205, .green = 214, .blue = 244 };
const theme: gpuzi.Theme = .{};

pub const options: gpuzi.Ui.Options = .{
    .entities = &.{
        .of(Gallery, 1),
        .of(gpuzi.Button, 1),
        .of(gpuzi.CheckBox, 1),
        .of(gpuzi.Switch, 1),
        .of(gpuzi.RadioGroup, 1),
        .of(gpuzi.Slider, 1),
        .of(gpuzi.Select, 1),
        .of(gpuzi.SelectList, 1),
        .of(gpuzi.TextField, 1),
        .of(gpuzi.TextArea, 1),
    },
    .limits = .{ .nodes = 256, .text_size = 8 << 10, .glyphs = 4 << 10, .keys = 64 },
    .images = .{ .count_max = 1, .pixels_bytes_max = 64 << 10, .file_bytes_max = 4 << 10 },
};

/// Our own drawing, made for the gallery.
const mark_png = @embedFile("gallery_mark.png");

/// Where the chart goes through, in a box of 120 x 36.
const chart: []const [2]f32 = &.{
    .{ 2, 30 }, .{ 20, 22 }, .{ 38, 26 }, .{ 56, 12 }, .{ 74, 16 }, .{ 92, 6 }, .{ 118, 9 },
};

pub const Gallery = struct {
    const Builder = gpuzi.Builder;
    const Context = gpuzi.Context(Gallery);

    state: struct {
        button: gpuzi.Entity(gpuzi.Button),
        check_box: gpuzi.Entity(gpuzi.CheckBox),
        switch_: gpuzi.Entity(gpuzi.Switch),
        radio: gpuzi.Entity(gpuzi.RadioGroup),
        slider: gpuzi.Entity(gpuzi.Slider),
        select: gpuzi.Entity(gpuzi.Select),
        field: gpuzi.Entity(gpuzi.TextField),
        area: gpuzi.Entity(gpuzi.TextArea),
        mark: gpuzi.Image,
        pressed: u32 = 0,
        submitted: u32 = 0,
    },

    pub fn pressed(gallery: *Gallery, context: *Context) void {
        gallery.state.pressed +|= 1;
        context.notify();
    }

    pub fn submitted(gallery: *Gallery, context: *Context) void {
        gallery.state.submitted +|= 1;
        context.notify();
    }

    pub fn changed(_: *Gallery, context: *Context) void {
        context.notify();
    }

    pub fn describe(gallery: *const Gallery, context: *const Context, builder: *Builder) !void {
        const state = &gallery.state;
        const value = context.read(state.slider).?.state.value;
        var buffer: [64]u8 = undefined;
        const said = std.fmt.bufPrint(&buffer, "Pressed {d}, sent {d}, at {d:.0}", .{
            state.pressed,
            state.submitted,
            value,
        }) catch unreachable;
        try builder.open(.{ .style = .{ .direction = .row, .padding = .all(20), .gap = 24 } });
        try builder.open(.{ .style = .{ .gap = 12, .align_items = .start } });
        try builder.leaf(.{ .view = state.button.view() });
        try builder.leaf(.{ .view = state.check_box.view() });
        try builder.leaf(.{ .view = state.switch_.view() });
        try builder.leaf(.{ .view = state.radio.view() });
        try gpuzi.ProgressBar.add(.{ .done = value / 100, .name = "Done", .width = 180 }, builder);
        try builder.leaf(.{ .view = state.slider.view() });
        try builder.leaf(.{ .view = state.select.view() });
        builder.close();
        try builder.open(.{ .style = .{ .gap = 12, .align_items = .start } });
        try builder.leaf(.{ .view = state.field.view() });
        try builder.leaf(.{ .view = state.area.view() });
        try builder.leaf(.{ .text = .{ .bytes = said, .style = .{ .size = 13, .color = quiet } } });
        try builder.open(.{ .style = .{ .direction = .row, .gap = 12, .align_items = .center } });
        try builder.leaf(.{
            .style = .{ .width = .{ .points = 32 }, .height = .{ .points = 32 }, .shrink = 0 },
            .image = state.mark,
        });
        try builder.say(.{ .role = .image, .name = "Mark" });
        try builder.open(.{
            .style = .{ .width = .{ .points = 120 }, .height = .{ .points = 36 } },
            .fill = theme.surface,
            .radius = 4,
        });
        try builder.say(.{ .role = .image, .name = "Chart" });
        try gpuzi.Line.add(.{ .points = chart, .width = 2, .color = theme.accent }, builder);
        builder.close();
        builder.close();
        builder.close();
        builder.close();
    }
};

/// Every control, made and tied to the gallery. The text field and the area keep their text in
/// memory of `allocator`, which `ui` frees when it ends.
pub fn create(ui: *gpuzi.Ui, allocator: std.mem.Allocator) !gpuzi.Entity(Gallery) {
    const store = &ui.store;
    const box: gpuzi.Element = .{
        .style = .{
            .width = .{ .points = 180 },
            .padding = .{ .left = 8, .top = 6, .right = 8, .bottom = 6 },
        },
        .fill = theme.surface,
        .radius = theme.radius,
        .border_width = 1,
        .border_color = theme.border,
    };
    var area_box = box;
    area_box.style.height = .{ .points = 96 };
    const gallery = try store.create(Gallery, .{ .state = .{
        .button = try store.create(gpuzi.Button, .{ .data = .{ .label = "Press me" } }),
        .check_box = try store.create(gpuzi.CheckBox, .{ .data = .{ .label = "Wifi" } }),
        .switch_ = try store.create(gpuzi.Switch, .{ .data = .{ .label = "Dark" } }),
        .radio = try store.create(gpuzi.RadioGroup, .{ .data = .{
            .options = &.{ "Small", "Medium", "Large" },
        } }),
        .slider = try store.create(gpuzi.Slider, .{
            .state = .{ .value = 40, .min = 0, .max = 100, .step = 1 },
            .data = .{ .name = "Level", .width = 180 },
        }),
        .select = try store.create(gpuzi.Select, .{ .data = .{
            .options = &.{ "Mocha", "Macchiato", "Frappé", "Latte", "Espresso", "Cortado" },
            .name = "Drink",
            .width = 180,
        } }),
        .field = try writable(gpuzi.TextField, ui, allocator, box, "Name", 64),
        .area = try writable(gpuzi.TextArea, ui, allocator, area_box, "Notes", 1 << 10),
        .mark = try ui.load_image(mark_png),
    } });
    tie(ui, gallery);
    return gallery;
}

fn writable(
    comptime Writable: type,
    ui: *gpuzi.Ui,
    allocator: std.mem.Allocator,
    box: gpuzi.Element,
    placeholder: []const u8,
    bytes_max: u32,
) !gpuzi.Entity(Writable) {
    var made: Writable = try .init(allocator, .{
        .bytes_max = bytes_max,
        .placeholder = placeholder,
        .text = .{ .size = 14, .color = text_color },
        .placeholder_color = quiet,
        .caret_color = text_color,
        .box = box,
        .border_focused = theme.focus,
    });
    return ui.store.create(Writable, made) catch |failure| {
        made.deinit();
        return failure;
    };
}

/// The gallery hears what the controls say.
fn tie(ui: *gpuzi.Ui, gallery: gpuzi.Entity(Gallery)) void {
    const store = &ui.store;
    const state = store.read(gallery).?.state;
    var button = store.lease(state.button).?;
    button.value.state.on_press = gallery.on(.pressed);
    button.release();
    var slider = store.lease(state.slider).?;
    slider.value.state.on_change = gallery.on(.changed);
    slider.release();
    var field = store.lease(state.field).?;
    field.value.state.on_submit = gallery.on(.submitted);
    field.release();
    var area = store.lease(state.area).?;
    area.value.state.on_submit = gallery.on(.submitted);
    area.release();
}
