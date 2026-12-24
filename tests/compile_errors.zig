//! One mistake per name in `Mistake`. The build checks that each one stops the compilation, and
//! that the error names what is wrong.

const std = @import("std");
const core = @import("core");
const options = @import("options");
const platform = @import("platform");

const Mistake = enum {
    none,
    state_pointer,
    outside_state,
    data_without_deinit,
    unknown_handler,
    handler_shape,
    handler_argument,
    handler_in_another_field,
    handler_not_given,
    not_a_view,
    change_while_describing,
    unknown_action,
    unknown_key,
    repeated_shortcut,
    channel_for_window,
};

const mistake = std.meta.stringToEnum(Mistake, options.mistake).?;

const Counter = struct {
    const Context = core.Context(Counter);

    state: struct { count: u32 = 0 } = .{},

    pub fn increment(counter: *Counter, _: *Context) void {
        counter.state.count += 1;
    }

    pub fn reset(counter: *Counter) void {
        counter.state.count = 0;
    }

    pub fn add(counter: *Counter, _: *Context, amount: u32) void {
        counter.state.count += amount;
    }

    pub fn rename(_: *Counter, _: *Context, _: []const u8) void {}
};

const Text = struct { bytes: []const u8 };
const Form = struct { state: struct { name: u8 = 0, texts: [2]?Text } };
const Loose = struct { state: struct {} = .{}, count: u32 = 0 };
const Leak = struct { state: struct {} = .{}, data: std.ArrayList(u8) = .empty };

/// Describing must give the same answer however many times it is asked.
const Eager = struct {
    const Context = core.Context(Eager);

    state: struct {} = .{},

    pub fn describe(_: *const Eager, context: *const Context, builder: *core.Builder) !void {
        context.notify();
        try builder.leaf(.{});
    }
};

const Action = enum { open, quit };

/// Exported, because otherwise nobody would compile it.
export fn make_mistake() void {
    const counter: core.Entity(Counter) = .{ .handle = .{ .index = 0, .generation = 1 } };
    switch (mistake) {
        .none => _ = counter.on(.increment),
        .state_pointer => _ = core.Kind.of(Form, 1),
        .outside_state => _ = core.Kind.of(Loose, 1),
        .data_without_deinit => _ = core.Kind.of(Leak, 1),
        .unknown_handler => _ = counter.on(.incremet),
        .handler_shape => _ = counter.on(.reset),
        .handler_argument => _ = counter.on_with(.rename, "new"),
        .handler_in_another_field => {
            const keys: core.Keys = .{ .on_text = counter.on(.increment) };
            _ = keys;
        },
        .handler_not_given => {
            const element: core.Element = .{ .on_click = counter.on(.add) };
            _ = element;
        },
        .not_a_view => _ = counter.view(),
        .change_while_describing => _ = core.Kind.of(Eager, 1),
        .unknown_action => _ = core.shortcuts(Action, .{.{ "ctrl+q", .quitt }}),
        .unknown_key => _ = core.shortcuts(Action, .{.{ "ctrl+entr", .open }}),
        .repeated_shortcut => _ = core.shortcuts(Action, .{
            .{ "ctrl+shift+q", .quit },
            .{ "shift+ctrl+Q", .open },
        }),
        .channel_for_window => {
            const store: *core.Store = undefined;
            store.close_window(platform.ChannelIndex.of(1));
        },
    }
}
