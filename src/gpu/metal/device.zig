//! The graphics card of a Mac, and the shaders compiled for it. The windows share it.

const std = @import("std");
const stdx = @import("stdx");
const Id = objc.Id;
const create_pipeline = @import("renderer.zig").create_pipeline;
const objc = stdx.objc;
const send = objc.send;
const assert = stdx.assert;

extern fn MTLCreateSystemDefaultDevice() callconv(.c) Id;

/// The version 3.2 of the language. Nobody needs it to draw: the system takes its newest one when
/// it is told none, and in an app that it does not know that one takes twice as long to compile.
const language: usize = 3 << 16 | 2;
/// The first macOS that knows it.
const language_since: SystemVersion = .{ .major = 15, .minor = 0, .patch = 0 };

const SystemVersion = extern struct { major: isize, minor: isize, patch: isize };

fn knows_language() bool {
    const process = send(Id, objc.class("NSProcessInfo"), "processInfo", .{});
    const is_known = send(objc.Bool, process, "isOperatingSystemAtLeastVersion:", .{
        language_since,
    });
    return objc.is_yes(is_known);
}

/// Of Vulkan. Metal is part of the system, so nobody looks for it, and whoever gives one is
/// not heard.
pub const Loader = *const fn () callconv(.c) void;

pub const Device = struct {
    options: Options,
    handle: Id = null,
    queue: Id = null,
    library: Id = null,
    name: [256]u8 = @splat(0),
    /// Of the validation of Vulkan. The one of Metal is asked for from outside of the program and
    /// ends it, so here nobody counts.
    message_count: std.atomic.Value(u32) = .init(0),
    is_open: bool = false,
    windows_count: u32 = 0,
    /// What draws in a window, made by the thread that opened the device. Null without one.
    pipeline: Id = null,
    /// The first start of an app waits long for its shader, so a thread does it while the system
    /// makes the window.
    opening: ?std.Thread = null,
    /// Written by the thread, and read when it ended.
    failure: ?Error = null,

    /// The same as with Vulkan, so that nobody above has to ask which one it is.
    pub const Options = struct {
        loader: Loader,
        validation: bool = false,
        prints_messages: bool = true,
        display: ?*anyopaque = null,
        /// Never here.
        x11_visual: ?u32 = null,
        is_wide: bool = false,
        prefer: enum { fastest, software } = .fastest,
        in_threads: bool = true,
    };

    pub const Error = error{ MetalMissing, ShaderRefused, OutOfDeviceMemory };

    pub fn init(device: *Device, options: Options) Error!void {
        device.prepare(options);
        try device.open();
    }

    /// Nothing is asked of the system until `open`.
    pub fn prepare(device: *Device, options: Options) void {
        device.* = .{ .options = options };
    }

    pub fn deinit(device: *Device) void {
        assert(device.windows_count == 0);
        if (device.opening) |thread| thread.join();
        device.opening = null;
        device.release_all();
        device.* = .{ .options = device.options };
    }

    /// After it was lost. The windows destroyed what they had of the old one.
    pub fn reopen(device: *Device) Error!void {
        device.release_all();
        try device.open();
    }

    fn release_all(device: *Device) void {
        inline for (.{
            &device.pipeline, &device.library, &device.queue, &device.handle,
        }) |object| {
            objc.release(object.*);
            object.* = null;
        }
        device.is_open = false;
    }

    /// After `prepare`. The device may not move from here on. Without a thread the first frame does
    /// the work.
    pub fn start_opening(device: *Device) void {
        assert(device.opening == null);
        device.opening = std.Thread.spawn(.{}, open_in_thread, .{device}) catch null;
    }

    /// Whoever wants the device waits for it in `open`.
    fn open_in_thread(device: *Device) void {
        device.open_now() catch |failure| {
            device.failure = failure;
            return;
        };
        const pool: objc.Pool = .start();
        defer pool.end();
        // Whoever draws tries again, and says why it cannot be.
        device.pipeline = create_pipeline(device, .bgra8, "primitive_fragment") catch null;
    }

    pub fn open(device: *Device) Error!void {
        const thread = device.opening orelse return device.open_now();
        thread.join();
        device.opening = null;
        defer device.failure = null;
        if (device.failure) |failure| return failure;
    }

    fn open_now(device: *Device) Error!void {
        assert(!device.is_open);
        const pool: objc.Pool = .start();
        defer pool.end();
        errdefer device.release_all();
        device.handle = MTLCreateSystemDefaultDevice() orelse return error.MetalMissing;
        const name = objc.bytes_of(send(Id, device.handle, "name", .{}));
        const size = @min(name.len, device.name.len - 1);
        @memcpy(device.name[0..size], name[0..size]);
        device.queue = send(Id, device.handle, "newCommandQueue", .{}) orelse
            return error.OutOfDeviceMemory;
        device.library = try device.compile(@embedFile("primitive.metal"));
        device.is_open = true;
    }

    /// The system compiles the source and keeps the result, so only the first start of an app
    /// pays for it, and nobody needs Xcode to build one.
    fn compile(device: *const Device, comptime text: [:0]const u8) Error!Id {
        const source = objc.string(text);
        const options = objc.new("MTLCompileOptions");
        defer objc.release(options);
        if (knows_language()) send(void, options, "setLanguageVersion:", .{language});
        var failure: Id = null;
        const library = send(
            Id,
            device.handle,
            "newLibraryWithSource:options:error:",
            .{ source, options, @as(*Id, &failure) },
        );
        if (library != null) return library;
        const reason = send(Id, failure, "localizedDescription", .{});
        stdx.log.err("Metal refuses the shader: {s}", .{objc.bytes_of(reason)});
        return error.ShaderRefused;
    }

    /// Whether the processor and the graphics card share it, as in every Mac made by Apple itself.
    pub fn has_one_memory(device: *const Device) bool {
        return objc.is_yes(send(objc.Bool, device.handle, "hasUnifiedMemory", .{}));
    }

    /// Memory that the processor writes and the graphics card reads, or the other way round. On a
    /// Mac with one memory nothing is copied.
    pub fn create_buffer(device: *const Device, size: u32) Error!Buffer {
        assert(size > 0);
        const shared: usize = 0;
        const handle = send(Id, device.handle, "newBufferWithLength:options:", .{
            @as(usize, size), shared,
        }) orelse return error.OutOfDeviceMemory;
        const bytes = send(?[*]u8, handle, "contents", .{}).?;
        return .{ .handle = handle, .bytes = bytes[0..size] };
    }
};

pub const Buffer = struct {
    handle: Id = null,
    bytes: []u8 = &.{},

    pub fn deinit(buffer: *Buffer) void {
        objc.release(buffer.handle);
        buffer.* = .{};
    }
};

fn nobody() callconv(.c) void {}

test "metal: a shader is not compiled as the newest version of the language" {
    var device: Device = undefined;
    device.init(.{ .loader = &nobody }) catch |failure| switch (failure) {
        error.MetalMissing => return error.SkipZigTest,
        else => return failure,
    };
    defer device.deinit();
    const pool: objc.Pool = .start();
    defer pool.end();
    // A Mac that does not know this one has an older one as its newest.
    const library = try device.compile(
        \\#include <metal_stdlib>
        \\static_assert(__METAL_VERSION__ <= 320, "a newer version");
    );
    objc.release(library);
}

test "metal: a device that a thread opens is there for the first who needs it, and for nobody" {
    var device: Device = undefined;
    for ([_]bool{ true, false }) |is_needed| {
        device.prepare(.{ .loader = &nobody });
        device.start_opening();
        // An app whose window could not be made goes away without having asked for it.
        defer device.deinit();
        if (!is_needed) continue;
        device.open() catch |failure| switch (failure) {
            error.MetalMissing => return error.SkipZigTest,
            else => return failure,
        };
        try std.testing.expect(device.is_open and device.pipeline != null);
        // One that is lost is opened again without a thread.
        try device.reopen();
        try std.testing.expect(device.is_open and device.opening == null);
    }
}

test "metal: what fails in the thread that opens is said once, and asking again tries again" {
    const failing = struct {
        fn open(device: *Device) void {
            device.failure = error.MetalMissing;
        }
    };
    var device: Device = undefined;
    device.prepare(.{ .loader = &nobody });
    defer device.deinit();
    device.opening = try std.Thread.spawn(.{}, failing.open, .{&device});
    try std.testing.expectError(error.MetalMissing, device.open());
    try std.testing.expect(!device.is_open and device.opening == null);
    device.open() catch |failure| switch (failure) {
        error.MetalMissing => return error.SkipZigTest,
        else => return failure,
    };
    try std.testing.expect(device.is_open);
}
