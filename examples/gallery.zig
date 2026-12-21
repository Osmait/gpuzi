//! Every control of phase 6 in one window. The select at the bottom opens its list in a popup,
//! which leaves the window when the window is short.
//!
//! gallery [--validation]

const std = @import("std");
const gpuzi = @import("gpuzi");

const ink: gpuzi.Color = .{ .red = 17, .green = 17, .blue = 27 };
const quiet: gpuzi.Color = .{ .red = 147, .green = 153, .blue = 178 };

const Gallery = struct {
    const Builder = gpuzi.Builder;
    const Context = gpuzi.Context(Gallery);

    state: struct {
        button: gpuzi.Entity(gpuzi.Button),
        check_box: gpuzi.Entity(gpuzi.CheckBox),
        switch_: gpuzi.Entity(gpuzi.Switch),
        radio: gpuzi.Entity(gpuzi.RadioGroup),
        slider: gpuzi.Entity(gpuzi.Slider),
        select: gpuzi.Entity(gpuzi.Select),
        pressed: u32 = 0,
    },

    pub fn pressed(gallery: *Gallery, context: *Context) void {
        gallery.state.pressed +|= 1;
        context.notify();
    }

    pub fn changed(_: *Gallery, context: *Context) void {
        context.notify();
    }

    pub fn describe(gallery: *const Gallery, context: *const Context, builder: *Builder) !void {
        const state = &gallery.state;
        const value = context.read(state.slider).?.state.value;
        var buffer: [64]u8 = undefined;
        const said = std.fmt.bufPrint(&buffer, "Pressed {d} times, at {d:.0}", .{
            state.pressed,
            value,
        }) catch unreachable;
        try builder.open(.{ .style = .{ .padding = .all(24), .gap = 14, .align_items = .start } });
        try builder.leaf(.{ .view = state.button.view() });
        try builder.leaf(.{ .view = state.check_box.view() });
        try builder.leaf(.{ .view = state.switch_.view() });
        try builder.leaf(.{ .view = state.radio.view() });
        try gpuzi.ProgressBar.add(.{ .done = value / 100 }, builder);
        try builder.leaf(.{ .view = state.slider.view() });
        try builder.leaf(.{ .text = .{ .bytes = said, .style = .{ .size = 13, .color = quiet } } });
        try builder.leaf(.{ .view = state.select.view() });
        builder.close();
    }
};

pub fn main(init: std.process.Init) !void {
    const words = try init.minimal.args.toSlice(init.arena.allocator());
    const validation = words.len > 1 and std.mem.eql(u8, words[1], "--validation");
    if (words.len > 1 and !validation) return error.UnknownFlag;
    var ui: gpuzi.Ui = try .init(init.gpa, .{ .entities = &.{
        .of(Gallery, 1),
        .of(gpuzi.Button, 1),
        .of(gpuzi.CheckBox, 1),
        .of(gpuzi.Switch, 1),
        .of(gpuzi.RadioGroup, 1),
        .of(gpuzi.Slider, 1),
        .of(gpuzi.Select, 1),
        .of(gpuzi.SelectList, 1),
    } });
    defer ui.deinit(init.gpa);
    const store = &ui.store;
    const gallery = try store.create(Gallery, .{ .state = .{
        .button = try store.create(gpuzi.Button, .{ .data = .{ .label = "Press me" } }),
        .check_box = try store.create(gpuzi.CheckBox, .{ .data = .{ .label = "Wifi" } }),
        .switch_ = try store.create(gpuzi.Switch, .{ .data = .{ .label = "Dark" } }),
        .radio = try store.create(gpuzi.RadioGroup, .{ .data = .{
            .options = &.{ "Small", "Medium", "Large" },
        } }),
        .slider = try store.create(gpuzi.Slider, .{
            .state = .{ .value = 40, .min = 0, .max = 100, .step = 1 },
            .data = .{},
        }),
        .select = try store.create(gpuzi.Select, .{ .data = .{
            .options = &.{ "Mocha", "Macchiato", "Frappé", "Latte", "Espresso", "Cortado" },
        } }),
    } });
    {
        const state = store.read(gallery).?.state;
        var button = store.lease(state.button).?;
        button.value.state.on_press = gallery.on(.pressed);
        button.release();
        var slider = store.lease(state.slider).?;
        slider.value.state.on_change = gallery.on(.changed);
        slider.release();
    }
    ui.show(gallery);
    var complaints: u32 = 0;
    var app: gpuzi.App = undefined;
    try app.init(init.gpa, .{
        .title = "gpuzi gallery",
        .app_id = "dev.gpuzi.gallery",
        .size = .{ .width = 360, .height = 440 },
        .background = ink,
        .validation = validation,
        .complaints = &complaints,
    });
    const result = app.run(ui.view());
    app.deinit();
    try result;
    if (complaints > 0) return error.ValidationComplained;
}
