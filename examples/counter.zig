//! The smallest app with something to press, and text in three directions of writing.
//!
//! counter [--validation]

const std = @import("std");
const gpuzi = @import("gpuzi");

const paper: gpuzi.Color = .{ .red = 205, .green = 214, .blue = 244 };
const quiet: gpuzi.Color = .{ .red = 147, .green = 153, .blue = 178 };
const surface: gpuzi.Color = .{ .red = 49, .green = 50, .blue = 68 };
const accent: gpuzi.Color = .{ .red = 137, .green = 180, .blue = 250 };
const ink: gpuzi.Color = .{ .red = 17, .green = 17, .blue = 27 };

const Counter = struct {
    const Builder = gpuzi.Builder;
    const Context = gpuzi.Context(Counter);

    state: struct { count: i32 = 0 } = .{},

    pub fn increment(counter: *Counter, context: *Context) void {
        // A person cannot reach the end, and a script must not break it.
        counter.state.count +|= 1;
        context.notify();
    }

    pub fn decrement(counter: *Counter, context: *Context) void {
        counter.state.count -|= 1;
        context.notify();
    }

    pub fn reset(counter: *Counter, context: *Context) void {
        counter.state.count = 0;
        context.notify();
    }

    pub fn describe(counter: *const Counter, context: *const Context, builder: *Builder) !void {
        var buffer: [16]u8 = undefined;
        const number = std.fmt.bufPrint(&buffer, "{d}", .{counter.state.count}) catch unreachable;
        try builder.open(.{
            .style = .{ .padding = .all(32), .gap = 24, .align_items = .center },
        });
        try builder.leaf(write("Counter", 22, paper));
        try builder.leaf(write(number, 72, accent));
        try builder.open(.{ .style = .{ .direction = .row, .gap = 12 } });
        try button(builder, "\u{2212}1", context.on(.decrement));
        try button(builder, "Reset", context.on(.reset));
        try button(builder, "+1", context.on(.increment));
        builder.close();
        for ([_][]const u8{
            "tiếng Việt",
            "مرحبا",
            "One line with مرحبا and tiếng Việt, and an emoji 👍🏽",
        }) |text| try builder.leaf(write(text, 16, quiet));
        builder.close();
    }

    fn write(text: []const u8, size: f32, color: gpuzi.Color) gpuzi.Element {
        return .{ .text = .{
            .bytes = text,
            .style = .{ .size = size, .color = color, .alignment = .center },
        } };
    }

    fn button(builder: *Builder, label: []const u8, handler: gpuzi.Handler) !void {
        var text = write(label, 16, paper);
        text.style.padding = .{ .left = 20, .top = 8, .right = 20, .bottom = 8 };
        text.fill = surface;
        text.radius = 8;
        text.on_click = handler;
        try builder.leaf(text);
    }
};

pub fn main(init: std.process.Init) !void {
    const words = try init.minimal.args.toSlice(init.arena.allocator());
    const validation = words.len > 1 and std.mem.eql(u8, words[1], "--validation");
    if (words.len > 1 and !validation) return error.UnknownFlag;
    var ui: gpuzi.Ui = try .init(init.gpa, .{ .entities = &.{.of(Counter, 1)} });
    defer ui.deinit(init.gpa);
    ui.show(try ui.create(Counter, .{}));
    var complaints: u32 = 0;
    var app: gpuzi.App = undefined;
    try app.init(init.gpa, .{
        .title = "gpuzi counter",
        .app_id = "dev.gpuzi.counter",
        .size = .{ .width = 480, .height = 420 },
        .background = ink,
        .vulkan = .{ .validation = validation, .complaints = &complaints },
    }, ui.view());
    const result = app.run();
    app.deinit();
    try result;
    if (complaints > 0) return error.ValidationComplained;
}
