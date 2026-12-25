//! The graphics card of a Mac, and the shaders compiled for it. The windows share it.

const std = @import("std");
const stdx = @import("stdx");
const Id = objc.Id;
const objc = stdx.objc;
const send = objc.send;
const assert = stdx.assert;

extern fn MTLCreateSystemDefaultDevice() callconv(.c) Id;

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
        device.release_all();
        device.* = .{ .options = device.options };
    }

    /// After it was lost. The windows destroyed what they had of the old one.
    pub fn reopen(device: *Device) Error!void {
        device.release_all();
        try device.open();
    }

    fn release_all(device: *Device) void {
        inline for (.{ &device.library, &device.queue, &device.handle }) |object| {
            objc.release(object.*);
            object.* = null;
        }
        device.is_open = false;
    }

    pub fn open(device: *Device) Error!void {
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
        device.library = try device.compile();
        device.is_open = true;
    }

    /// The system compiles the source and keeps the result, so only the first start of an app
    /// pays for it, and nobody needs Xcode to build one.
    fn compile(device: *const Device) Error!Id {
        const source = objc.string(@embedFile("primitive.metal"));
        var failure: Id = null;
        const library = send(
            Id,
            device.handle,
            "newLibraryWithSource:options:error:",
            .{ source, @as(Id, null), @as(*Id, &failure) },
        );
        if (library != null) return library;
        const reason = send(Id, failure, "localizedDescription", .{});
        stdx.log.err("Metal refuses the shader: {s}", .{objc.bytes_of(reason)});
        return error.ShaderRefused;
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
