//! A bar for the desktop of Hyprland: the workspaces, the title of the window and the time.
//!
//! bar [--output NAME] [--validation]
//! bar --check [FONT]      Needs neither a desktop nor a screen. The fonts of the computer are
//!                         used when none is given.

const std = @import("std");
const gpuzi = @import("gpuzi");
const check = @import("bar_check.zig").check;
const view = @import("bar_view.zig");

const Arguments = struct {
    output: ?[]const u8 = null,
    validation: bool = false,
    checks: bool = false,
    font: ?[]const u8 = null,
};

const no_layers =
    \\This desktop does not let a program be a part of it: it lacks wlr-layer-shell.
    \\
;
const no_hyprland =
    \\HYPRLAND_INSTANCE_SIGNATURE and XDG_RUNTIME_DIR are not set, so Hyprland cannot be found.
    \\
;

pub fn main(init: std.process.Init) !void {
    const arguments = try parse(try init.minimal.args.toSlice(init.arena.allocator()));
    if (arguments.checks) return check(init.gpa, init.io, arguments.font);
    while (true) {
        // The screen went away, or it is not there yet. The bar comes back with it.
        show(init, arguments) catch |failure| switch (failure) {
            error.SurfaceClosed, error.OutputMissing, error.CompositorDoesNotAnswer => {},
            error.LayerShellMissing => {
                std.debug.print(no_layers, .{});
                return failure;
            },
            else => return failure,
        };
        try init.io.sleep(.fromSeconds(1), .awake);
    }
}

fn parse(words: []const [:0]const u8) !Arguments {
    var arguments: Arguments = .{};
    var index: u32 = 1;
    while (index < words.len) : (index += 1) {
        const word = words[index];
        const next = if (index + 1 < words.len) words[index + 1] else null;
        if (std.mem.eql(u8, word, "--validation")) {
            arguments.validation = true;
        } else if (std.mem.eql(u8, word, "--output")) {
            arguments.output = next orelse return error.MissingValue;
            index += 1;
        } else if (std.mem.eql(u8, word, "--check")) {
            arguments.checks = true;
            arguments.font = next;
            index += 1;
        } else return error.UnknownFlag;
    }
    return arguments;
}

/// Returns when the bar is taken off the screen.
fn show(init: std.process.Init, arguments: Arguments) !void {
    const instance = init.environ_map.get("HYPRLAND_INSTANCE_SIGNATURE");
    const runtime = init.environ_map.get("XDG_RUNTIME_DIR");
    if (instance == null or runtime == null) {
        std.debug.print(no_hyprland, .{});
        return error.HyprlandMissing;
    }
    var buffers: [2][512]u8 = undefined;
    const format = "{s}/hypr/{s}/{s}";
    const events_path = try std.fmt.bufPrint(&buffers[0], format, .{
        runtime.?, instance.?, ".socket2.sock",
    });
    const answers_path = try std.fmt.bufPrint(&buffers[1], format, .{
        runtime.?, instance.?, ".socket.sock",
    });
    const scratch = try init.gpa.alloc(u8, view.scratch_size);
    defer init.gpa.free(scratch);

    var ui: gpuzi.Ui = try .init(init.gpa, view.options);
    defer ui.deinit(init.gpa);
    _ = try view.prepare(&ui, .{
        .channels = &ui.sources.channels,
        .events_path = events_path,
        .answers_path = answers_path,
        .scratch = scratch,
    });
    var complaints: u32 = 0;
    var app: gpuzi.App = undefined;
    try app.init(init.gpa, .{
        .title = "gpuzi bar",
        .app_id = "gpuzi-bar",
        .layer = .{
            .edge = .top,
            .size = .{ .width = 0, .height = view.height },
            .reserved = view.height,
            .output = arguments.output,
        },
        .background = view.base,
        .limits = .{ .primitives_max = view.primitives_max },
        .validation = arguments.validation,
        .complaints = &complaints,
    });
    const result = app.run(ui.view());
    app.deinit();
    try result;
    if (complaints > 0) return error.ValidationComplained;
}
