//! A popup that stays open while its window changes of graphics card.

const std = @import("std");
const scene = @import("scene");
const stdx = @import("stdx");
const Device = @import("device.zig").Device;
const Id = objc.Id;
const Popup = @import("popups.zig").Popup;
const Renderer = @import("renderer.zig").Renderer;
const objc = stdx.objc;
const send = objc.send;

const Method = *const fn () callconv(.c) void;
extern fn class_getMethodImplementation(objc.Class, objc.Selector) callconv(.c) ?Method;

fn nobody() callconv(.c) void {}

/// What a layer says of its device. The one that was lost is any object that is not the one in use,
/// because a Mac with a single graphics card has no other device to give.
const Answer = struct {
    device: Id,
    told_count: u32 = 0,

    fn device_of(layer: Id, _: objc.Selector) callconv(.c) Id {
        return objc.owner_of(Answer, layer).?.device;
    }

    fn set_device(layer: Id, name: objc.Selector, device: Id) callconv(.c) void {
        const answer = objc.owner_of(Answer, layer).?;
        answer.device = device;
        answer.told_count += 1;
        // The layer of the system needs it too, or it lends no image.
        const own = class_getMethodImplementation(objc.class("CAMetalLayer"), name).?;
        const tell: *const fn (Id, objc.Selector, Id) callconv(.c) void = @ptrCast(own);
        tell(layer, name, device);
    }
};

test "metal: a popup that was open with a device that is gone takes the one in use, once" {
    var device: Device = undefined;
    device.init(.{ .loader = &nobody }) catch |failure| switch (failure) {
        error.MetalMissing => return error.SkipZigTest,
        else => return failure,
    };
    defer device.deinit();
    const pool: objc.Pool = .start();
    defer pool.end();
    var renderer: Renderer = try .init(&device, .bgra8, .{
        .primitives_max = 1,
        .glyphs = .smallest,
    });
    defer renderer.deinit();
    const methods = [_]objc.Added{
        .{ .name = "device", .types = "@@:", .function = @ptrCast(&Answer.device_of) },
        .{ .name = "setDevice:", .types = "v@:@", .function = @ptrCast(&Answer.set_device) },
    };
    const kind = objc.define("GpuziLayerOfTest", "CAMetalLayer", &methods);
    const gone = objc.new("NSObject");
    defer objc.release(gone);
    var answer: Answer = .{ .device = gone };
    const layer = send(Id, kind, "alloc", .{});
    objc.set_owner(layer, &answer);
    const ready = send(Id, layer, "init", .{});
    defer objc.release(ready);
    answer = .{ .device = gone };
    // As large as before, so its size is no reason to prepare it.
    var popup: Popup = .{ .size = .{ .width = 8, .height = 8 } };
    for (0..2) |_| {
        const was_drawn = try popup.draw(&device, &renderer, 0, .srgb, .{
            .surface = @ptrCast(ready.?),
            .size = .{ .width = 8, .height = 8 },
            .offset = .{ 0, 0 },
            .primitives = &[_]scene.Primitive{},
        }, .{ .all = null, .named = .empty });
        try std.testing.expect(was_drawn);
        try std.testing.expectEqual(device.handle, answer.device);
        try std.testing.expectEqual(1, answer.told_count);
    }
    for (0..2) |slot| try renderer.wait_popup(@intCast(slot));
}
