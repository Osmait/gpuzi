//! Prints what the running compositor advertises.

const std = @import("std");
const wl = @import("wayland").client.wl;

pub fn main() !void {
    const display = try wl.Display.connect(null);
    defer display.disconnect();
    const registry = try display.getRegistry();
    defer registry.destroy();
    var count: u32 = 0;
    registry.setListener(*u32, on_registry, &count);
    if (display.roundtrip() != .SUCCESS) return error.RoundtripFailed;
    std.debug.print("{d} globals\n", .{count});
}

fn on_registry(_: *wl.Registry, event: wl.Registry.Event, count: *u32) void {
    switch (event) {
        .global => |global| {
            count.* += 1;
            std.debug.print("{s} {d}\n", .{ global.interface, global.version });
        },
        .global_remove => {},
    }
}
