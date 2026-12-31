//! One control of each kind. What they show is changed to what makes no sense while they are shown,
//! and so is what an app calls of them.

const std = @import("std");
const gpuzi = @import("gpuzi");
const Generator = @import("absurd.zig").Generator;
const View = @FieldType(gpuzi.ElementId, "view");
const Kind = @typeInfo(@FieldType(gpuzi.Ui.Options, "entities")).pointer.child;

pub const Controls = struct {
    button: gpuzi.Entity(gpuzi.Button),
    check_box: gpuzi.Entity(gpuzi.CheckBox),
    toggle: gpuzi.Entity(gpuzi.Switch),
    radio: gpuzi.Entity(gpuzi.RadioGroup),
    select: gpuzi.Entity(gpuzi.Select),
    slider: gpuzi.Entity(gpuzi.Slider),
    field: gpuzi.Entity(gpuzi.TextField),
    area: gpuzi.Entity(gpuzi.TextArea),
    menu: gpuzi.Entity(gpuzi.MenuButton),
    around: gpuzi.Entity(gpuzi.ContextMenu),
    tip: gpuzi.Entity(gpuzi.Tooltip),
    dialog: gpuzi.Entity(gpuzi.Dialog),
    bar: gpuzi.Entity(gpuzi.TitleBar),

    const names = @typeInfo(Controls).@"struct".field_names;
    pub const count = names.len;

    pub const kinds = [_]Kind{
        .of(gpuzi.Button, 1),     .of(gpuzi.CheckBox, 1),    .of(gpuzi.Switch, 1),
        .of(gpuzi.RadioGroup, 1), .of(gpuzi.Select, 1),      .of(gpuzi.SelectList, 1),
        .of(gpuzi.Slider, 1),     .of(gpuzi.TextField, 1),   .of(gpuzi.TextArea, 1),
        .of(gpuzi.MenuButton, 1), .of(gpuzi.ContextMenu, 1), .of(gpuzi.Menu, 2),
        .of(gpuzi.Tooltip, 1),    .of(gpuzi.TooltipText, 1), .of(gpuzi.Dialog, 1),
        .of(gpuzi.TitleBar, 1),   .of(Inside, 3),
    };

    pub fn views(controls: Controls) [count]View {
        var all: [count]View = undefined;
        inline for (names, &all) |name, *each| each.* = @field(controls, name).view();
        return all;
    }

    pub fn put_in(gpa: std.mem.Allocator, ui: *gpuzi.Ui) !Controls {
        const field: gpuzi.TextField = try .init(gpa, .{ .bytes_max = 64 });
        const area: gpuzi.TextArea = try .init(gpa, .{ .bytes_max = 256 });
        const none: gpuzi.MenuContent = .{ .entries = &.{} };
        return .{
            .button = try ui.create(gpuzi.Button, .{ .data = .{ .label = "One" } }),
            .check_box = try ui.create(gpuzi.CheckBox, .{ .data = .{ .label = "Two" } }),
            .toggle = try ui.create(gpuzi.Switch, .{ .data = .{ .label = "Three" } }),
            .radio = try ui.create(gpuzi.RadioGroup, .{ .data = .{ .options = &.{"a"} } }),
            .select = try ui.create(gpuzi.Select, .{ .data = .{ .options = &.{"a"} } }),
            .slider = try ui.create(gpuzi.Slider, .{}),
            .field = try ui.create(gpuzi.TextField, field),
            .area = try ui.create(gpuzi.TextArea, area),
            .menu = try ui.create(gpuzi.MenuButton, .{ .data = .{
                .label = "Four",
                .menu = none,
            } }),
            .around = try ui.create(gpuzi.ContextMenu, .{ .data = .{
                .content = (try ui.create(Inside, .{})).view(),
                .menu = none,
            } }),
            .tip = try ui.create(gpuzi.Tooltip, .{ .data = .{
                .content = (try ui.create(Inside, .{})).view(),
                .text = "Five",
            } }),
            .dialog = try ui.create(gpuzi.Dialog, .{ .data = .{
                .title = "Six",
                .content = (try ui.create(Inside, .{})).view(),
            } }),
            .bar = try ui.create(gpuzi.TitleBar, .{ .data = .{ .title = "Seven" } }),
        };
    }

    /// Everything that an app may write in them, but what they keep for themselves.
    pub fn change(controls: Controls, ui: *gpuzi.Ui, absurd: Generator) void {
        inline for (names) |name| {
            var lease = ui.lease(@field(controls, name)).?;
            defer lease.release();
            change_one(lease.value, absurd);
            lease.context.notify();
        }
    }

    /// One of them is asked for something, from a function of the app. Often the one that is seen,
    /// or nothing that opens would ever be used.
    pub fn act(controls: Controls, context: anytype, seen: usize, absurd: Generator) void {
        const is_other = absurd.prng.uintLessThan(u32, 4) == 0;
        const chosen = if (is_other) absurd.prng.uintLessThan(usize, count) else seen;
        inline for (names, 0..) |name, index| if (index == chosen) {
            var lease = context.lease(@field(controls, name)) orelse return;
            defer lease.release();
            act_on(lease.value, &lease.context, absurd);
        };
    }
};

/// What a menu, a tooltip and a dialog go around.
const Inside = struct {
    state: struct {} = .{},

    pub fn describe(
        _: *const Inside,
        _: *const gpuzi.Context(Inside),
        builder: *gpuzi.Builder,
    ) !void {
        try builder.leaf(.{ .key = 1, .text = .{ .bytes = "inside" } });
    }
};

fn change_one(control: anytype, absurd: Generator) void {
    const T = @TypeOf(control.*);
    switch (T) {
        gpuzi.TextField, gpuzi.TextArea => {
            // The rest says how much memory it was made with.
            const options = &control.data.options;
            inline for (.{ "placeholder", "name", "text", "is_private" }) |name| {
                @field(options, name) = absurd.any(@TypeOf(@field(options, name)));
            }
            inline for (.{ "style", "radius", "border_width" }) |name| {
                @field(options.box, name) = absurd.any(@TypeOf(@field(options.box, name)));
            }
        },
        gpuzi.MenuButton, gpuzi.ContextMenu, gpuzi.Tooltip, gpuzi.Dialog, gpuzi.TitleBar => {
            const Data = @FieldType(T, "data");
            inline for (@typeInfo(Data).@"struct".field_names) |name| {
                const Field = @FieldType(Data, name);
                // Whether it opens and shows something depends on the others, so often they stay.
                if (Field != View and Field != ?View and absurd.prng.boolean()) {
                    @field(control.data, name) = absurd.any(Field);
                }
            }
            const State = @FieldType(T, "state");
            inline for (@typeInfo(State).@"struct".field_names) |name| {
                if (comptime !std.mem.startsWith(u8, name, "on_")) continue;
                @field(control.state, name) = absurd.any(@FieldType(State, name));
            }
        },
        else => {
            const before = control.state;
            control.state = absurd.any(@TypeOf(before));
            if (@hasField(@TypeOf(before), "list")) control.state.list = before.list;
            control.data = absurd.any(@FieldType(T, "data"));
        },
    }
}

fn act_on(control: anytype, context: anytype, absurd: Generator) void {
    const prng = absurd.prng;
    switch (@TypeOf(control.*)) {
        gpuzi.Button => control.press(context),
        gpuzi.CheckBox, gpuzi.Switch => control.flip(context),
        gpuzi.RadioGroup => switch (prng.uintLessThan(u32, 2)) {
            0 => control.choose(context, absurd.any(u32)),
            else => control.act(context, absurd.any(gpuzi.ControlAction)),
        },
        gpuzi.Slider => switch (prng.uintLessThan(u32, 3)) {
            0 => control.set(context, absurd.any(f32)),
            1 => control.act(context, absurd.any(gpuzi.ControlAction)),
            else => control.dragged(context, absurd.any(gpuzi.Dragged)),
        },
        gpuzi.Select => switch (prng.uintLessThan(u32, 6)) {
            0 => control.set_options(context, control.data.options, absurd.any(u32)),
            1 => control.pick(context, absurd.any(u32)),
            2 => control.toggle(context),
            3 => control.choose(context, absurd.any(u32)),
            4 => control.act(context, absurd.any(gpuzi.ControlAction)),
            else => control.dismiss(context),
        },
        gpuzi.TextField, gpuzi.TextArea => for (0..3) |_| write_in(control, context, absurd),
        gpuzi.MenuButton => switch (prng.uintLessThan(u32, 3)) {
            0 => control.open(context),
            1 => control.act(context, absurd.any(gpuzi.MenuAction)),
            else => control.close(context),
        },
        gpuzi.ContextMenu => switch (prng.uintLessThan(u32, 4)) {
            0 => {
                var pressed = absurd.any(gpuzi.Pressed);
                pressed.button = .right;
                control.press(context, pressed);
            },
            1 => control.open_pressed(context),
            2 => control.act(context, absurd.any(gpuzi.MenuAction)),
            else => control.close(context),
        },
        gpuzi.Tooltip => switch (prng.uintLessThan(u32, 2)) {
            0 => control.point(context, absurd.any(gpuzi.Hovered)),
            else => control.leave(context),
        },
        gpuzi.Dialog => switch (prng.uintLessThan(u32, 2)) {
            0 => control.act(context, .close),
            else => control.leave(context),
        },
        // Nobody asks it for anything.
        gpuzi.TitleBar => {},
        else => comptime unreachable,
    }
}

fn write_in(field: anytype, context: anytype, absurd: Generator) void {
    const words = absurd.any([]const u8);
    switch (absurd.prng.uintLessThan(u32, 8)) {
        // What does not fit is refused, and that is right.
        0 => field.set_text(context, words) catch {},
        // The same.
        1 => field.insert(context, words) catch {},
        // The same.
        2 => field.surround(context, words) catch {},
        3 => field.point(context, absurd.any(gpuzi.Pointed)),
        4 => field.act_area(context, absurd.any(gpuzi.AreaAction)),
        5 => {
            // Only what came from there may go back.
            var room: [2 << 10]u8 = undefined;
            if (field.snapshot(&room)) |size| field.restore(room[0..size]);
        },
        6 => field.pasted(context, .failed),
        else => field.act(context, absurd.any(gpuzi.TextAction)),
    }
}
