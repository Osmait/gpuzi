//! The part of PipeWire that shows a screen. It is opened when an app asks for one, so an app that
//! never does needs no PipeWire, neither to be built nor to run (ADR 0133).
//!
//! The layouts are those of its version 0.3, which it keeps for the programs that exist.

const std = @import("std");
const builtin = @import("builtin");

const Opaque = *anyopaque;

pub const Pair = extern struct { key: [*:0]const u8, value: [*:0]const u8 };
pub const Pairs = extern struct { flags: u32 = 0, count: u32, items: [*]const Pair };

/// A list of functions, and who they are of.
pub const Interface = extern struct {
    name: ?[*:0]const u8,
    version: u32,
    functions: *const LoopControl,
    owner: ?Opaque,
};

pub const LoopControl = extern struct {
    version: u32,
    descriptor: *const fn (?Opaque) callconv(.c) c_int,
    add_hook: ?*const anyopaque,
    enter: *const fn (?Opaque) callconv(.c) void,
    leave: *const fn (?Opaque) callconv(.c) void,
    /// Up to so many milliseconds. Less than zero is an error.
    iterate: *const fn (?Opaque, c_int) callconv(.c) c_int,
};

pub const Loop = extern struct { system: ?Opaque, loop: ?Opaque, control: *const Interface };

pub const State = enum(c_int) { failed = -1, unconnected, connecting, paused, streaming, _ };

pub const Events = extern struct {
    version: u32 = 2,
    destroy: ?*const anyopaque = null,
    state_changed: ?*const fn (?Opaque, State, State, ?[*:0]const u8) callconv(.c) void = null,
    control_info: ?*const anyopaque = null,
    io_changed: ?*const anyopaque = null,
    param_changed: ?*const fn (?Opaque, u32, ?[*]const u8) callconv(.c) void = null,
    add_buffer: ?*const anyopaque = null,
    remove_buffer: ?*const fn (?Opaque, *Buffer) callconv(.c) void = null,
    process: ?*const fn (?Opaque) callconv(.c) void = null,
    drained: ?*const anyopaque = null,
    command: ?*const anyopaque = null,
    trigger_done: ?*const anyopaque = null,
};

pub const Chunk = extern struct { offset: u32, size: u32, stride: i32, flags: u32 };
pub const Memory = extern struct {
    kind: u32,
    flags: u32 = 0,
    descriptor: i64 = -1,
    map_offset: u32 = 0,
    size_max: u32,
    bytes: ?[*]const u8,
    chunk: ?*const Chunk,
};
pub const Meta = extern struct { kind: u32, size: u32, data: ?*const anyopaque };
pub const Region = extern struct { x: i32, y: i32, width: u32, height: u32 };
pub const Held = extern struct {
    metas_count: u32,
    memories_count: u32,
    /// Null when there is none of them.
    metas: ?[*]const Meta,
    memories: ?[*]const Memory,
};
pub const Buffer = extern struct { held: *const Held };

pub const chunk_corrupted = 1;
pub const meta_crop = 2;
pub const memory_kinds = (1 << 1) | (1 << 2);

/// What PipeWire keeps of a listener.
pub const Hook = extern struct { bytes: [6]usize = @splat(0) };

pub const Library = struct {
    pw_init: *const fn (?*c_int, ?Opaque) callconv(.c) void,
    pw_main_loop_new: *const fn (?*const Pairs) callconv(.c) ?Opaque,
    pw_main_loop_get_loop: *const fn (Opaque) callconv(.c) *const Loop,
    pw_main_loop_destroy: *const fn (Opaque) callconv(.c) void,
    pw_context_new: *const fn (*const Loop, ?Opaque, usize) callconv(.c) ?Opaque,
    /// The descriptor is of the library from here on, also when it fails.
    pw_context_connect_fd: *const fn (Opaque, c_int, ?Opaque, usize) callconv(.c) ?Opaque,
    pw_context_destroy: *const fn (Opaque) callconv(.c) void,
    pw_core_disconnect: *const fn (Opaque) callconv(.c) c_int,
    pw_properties_new_dict: *const fn (*const Pairs) callconv(.c) ?Opaque,
    pw_stream_new: *const fn (Opaque, [*:0]const u8, ?Opaque) callconv(.c) ?Opaque,
    pw_stream_add_listener: *const fn (Opaque, *Hook, *const Events, ?Opaque) callconv(.c) void,
    pw_stream_connect: *const fn (
        Opaque,
        c_int,
        u32,
        c_int,
        [*]const *const anyopaque,
        u32,
    ) callconv(.c) c_int,
    pw_stream_update_params: *const fn (
        Opaque,
        [*]const *const anyopaque,
        u32,
    ) callconv(.c) c_int,
    pw_stream_dequeue_buffer: *const fn (Opaque) callconv(.c) ?*Buffer,
    pw_stream_queue_buffer: *const fn (Opaque, *Buffer) callconv(.c) c_int,
    pw_stream_destroy: *const fn (Opaque) callconv(.c) void,

    /// Null when this computer has none. It stays open: its own threads may still end after the
    /// last call, and opening it again is free.
    pub fn open() ?Library {
        if (builtin.os.tag != .linux) return null;
        const handle = std.c.dlopen("libpipewire-0.3.so.0", .{ .NOW = true }) orelse return null;
        var library: Library = undefined;
        inline for (@typeInfo(Library).@"struct".field_names) |name| {
            const found = std.c.dlsym(handle, name) orelse return null;
            @field(library, name) = @ptrCast(@alignCast(found));
        }
        return library;
    }
};

test "pipewire: the layouts are those of its headers" {
    const expect_equal = std.testing.expectEqual;
    if (@sizeOf(usize) != 8) return;
    try expect_equal(96, @sizeOf(Events));
    try expect_equal(40, @offsetOf(Events, "param_changed"));
    try expect_equal(64, @offsetOf(Events, "process"));
    try expect_equal(40, @sizeOf(Memory));
    try expect_equal(20, @offsetOf(Memory, "size_max"));
    try expect_equal(24, @offsetOf(Memory, "bytes"));
    try expect_equal(24, @sizeOf(Held));
    try expect_equal(16, @offsetOf(Loop, "control"));
    try expect_equal(32, @sizeOf(Interface));
    try expect_equal(40, @offsetOf(LoopControl, "iterate"));
    try expect_equal(48, @sizeOf(Hook));
}
