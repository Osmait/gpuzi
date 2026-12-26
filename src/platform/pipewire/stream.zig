//! The pictures of a screen as PipeWire gives them. All of it runs in the thread of the app: its
//! loop has a descriptor, and the app waits for it together with the rest.

const std = @import("std");
const stdx = @import("stdx");
const sockets = @import("../system.zig").sockets;
const Library = @import("library.zig").Library;
const PollList = @import("../poll_list.zig").PollList;
const library_zig = @import("library.zig");
const pod = @import("pod.zig");
const assert = stdx.assert;

const Buffer = library_zig.Buffer;
const side_max = stdx.VideoRoom.side_max;
/// The format that `SPA_VIDEO_FORMAT_BGRx` and the others have.
const Pixels = enum(u32) { rgbx = 7, bgrx = 8, rgba = 11, bgra = 12 };
const buffers_wanted = 4;
const input = 0;
const auto_connect = 1;
const map_buffers = 4;
const dont_reconnect = 128;

/// PipeWire keeps its address from `open` to `close`.
pub const Stream = struct {
    library: Library,
    loop: ?*anyopaque = null,
    control: ?*const library_zig.Interface = null,
    context: ?*anyopaque = null,
    core: ?*anyopaque = null,
    stream: ?*anyopaque = null,
    hook: library_zig.Hook = .{},
    format: ?Format = null,
    /// The newest picture. PipeWire does not write in it until it is given back.
    held: ?*Buffer = null,
    /// It came after the last `take_news`.
    is_new: bool = false,
    is_over: bool = false,
    place: ?PollList.Place = null,

    const Format = struct { pixels: Pixels, width: u32, height: u32 };

    const events: library_zig.Events = .{
        .state_changed = &on_state,
        .param_changed = &on_param,
        .remove_buffer = &on_remove,
        .process = &on_process,
    };

    /// `descriptor` is of the stream from here on, also after an error. `node` is what the portal
    /// calls the screen.
    pub fn open(
        stream: *Stream,
        library: Library,
        descriptor: sockets.File,
        node: u32,
    ) error{NoPipeWire}!void {
        stream.* = .{ .library = library };
        errdefer stream.close();
        stream.connect(descriptor) catch |failure| {
            if (stream.core == null) stdx.log.warn("PipeWire does not answer", .{});
            return failure;
        };
        const properties = library.pw_properties_new_dict(&.{ .count = 3, .items = &.{
            .{ .key = "media.type", .value = "Video" },
            .{ .key = "media.category", .value = "Capture" },
            .{ .key = "media.role", .value = "Screen" },
        } });
        stream.stream = library.pw_stream_new(stream.core.?, "screen", properties) orelse
            return error.NoPipeWire;
        library.pw_stream_add_listener(stream.stream.?, &stream.hook, &events, stream);
        var formats: pod.Writer = .{};
        write_formats(&formats);
        const flags = auto_connect | map_buffers | dont_reconnect;
        const params = [_]*const anyopaque{formats.finish()};
        const answer = library.pw_stream_connect(
            stream.stream.?,
            input,
            node,
            flags,
            &params,
            params.len,
        );
        if (answer < 0) return error.NoPipeWire;
    }

    fn connect(stream: *Stream, descriptor: sockets.File) error{NoPipeWire}!void {
        const library = &stream.library;
        var is_given = false;
        defer if (!is_given) {
            sockets.close_file(descriptor);
        };
        library.pw_init(null, null);
        stream.loop = library.pw_main_loop_new(null) orelse return error.NoPipeWire;
        const loop = library.pw_main_loop_get_loop(stream.loop.?);
        stream.control = loop.control;
        loop.control.functions.enter(loop.control.owner);
        stream.context = library.pw_context_new(loop, null, 0) orelse return error.NoPipeWire;
        is_given = true;
        const given = sockets.for_library(descriptor);
        stream.core = library.pw_context_connect_fd(stream.context.?, given, null, 0) orelse
            return error.NoPipeWire;
    }

    /// Also after an `open` that stopped half way.
    pub fn close(stream: *Stream) void {
        const library = &stream.library;
        if (stream.stream) |one| {
            stream.give_back();
            library.pw_stream_destroy(one);
        }
        if (stream.core) |core| _ = library.pw_core_disconnect(core);
        if (stream.context) |context| library.pw_context_destroy(context);
        if (stream.control) |control| control.functions.leave(control.owner);
        if (stream.loop) |loop| library.pw_main_loop_destroy(loop);
        stream.* = undefined;
    }

    fn write_formats(writer: *pod.Writer) void {
        const Key = pod.Key;
        writer.start(.format, .formats);
        writer.value(Key.media, .id, &.{2});
        writer.value(Key.submedia, .id, &.{1});
        const liked = [_]u32{
            @backingInt(Pixels.bgrx),
            @backingInt(Pixels.bgrx),
            @backingInt(Pixels.bgra),
            @backingInt(Pixels.rgbx),
            @backingInt(Pixels.rgba),
        };
        writer.choice(Key.pixels, .one_of, .id, 1, &liked);
        const sizes = [_]u32{ 1_920, 1_080, 1, 1, side_max, side_max };
        writer.choice(Key.size, .range, .rectangle, 2, &sizes);
        // Zero is of who only gives a picture when something changed.
        writer.choice(Key.rate, .range, .fraction, 2, &.{ 60, 1, 0, 1, 1_000, 1 });
    }

    pub fn prepare_wait(stream: *Stream, list: *PollList) void {
        const control = stream.control.?;
        const descriptor = control.functions.descriptor(control.owner);
        stream.place = list.add(sockets.of_library(descriptor), .read);
    }

    pub fn after_wait(stream: *Stream, list: *const PollList) void {
        const place = stream.place orelse return;
        stream.place = null;
        if (list.is_ready(place)) stream.turn();
    }

    /// What arrived, without waiting for more. What `frame` gave before is not valid any more.
    fn turn(stream: *Stream) void {
        const control = stream.control.?;
        if (control.functions.iterate(control.owner, 0) < 0) stream.is_over = true;
    }

    /// Whether there is a picture that nobody was told of. Once for each.
    pub fn take_news(stream: *Stream) bool {
        defer stream.is_new = false;
        return stream.is_new and stream.held != null;
    }

    /// The newest one. Its bytes are valid until the next wait.
    pub fn frame(stream: *const Stream) ?stdx.VideoFrame {
        const format = stream.format orelse return null;
        return read_frame(format, (stream.held orelse return null).held);
    }

    fn give_back(stream: *Stream) void {
        const buffer = stream.held orelse return;
        stream.held = null;
        _ = stream.library.pw_stream_queue_buffer(stream.stream.?, buffer);
    }

    fn of(data: ?*anyopaque) *Stream {
        return @ptrCast(@alignCast(data.?));
    }

    fn on_state(
        data: ?*anyopaque,
        before: library_zig.State,
        now: library_zig.State,
        failure: ?[*:0]const u8,
    ) callconv(.c) void {
        const stream = of(data);
        switch (now) {
            .failed => {
                const words = if (failure) |some| std.mem.span(some) else "no reason";
                stdx.log.warn("PipeWire ended the picture of a screen: {s}", .{words});
                stream.is_over = true;
            },
            // Who gave the pictures is gone.
            .unconnected => if (before != .unconnected) {
                stream.is_over = true;
            },
            else => {},
        }
    }

    fn on_param(data: ?*anyopaque, id: u32, value: ?[*]const u8) callconv(.c) void {
        const stream = of(data);
        if (id != @backingInt(pod.Param.format)) return;
        stream.format = null;
        const bytes = value orelse return;
        const size: u32 = @bitCast(bytes[0..4].*);
        stream.format = read_format(bytes[0 .. 8 + @as(usize, size)]) orelse {
            stream.is_over = true;
            return;
        };
        var buffers: pod.Writer = .{};
        buffers.start(.buffers, .buffers);
        const counts = [_]u32{ buffers_wanted, 2, 8 };
        buffers.choice(pod.Key.buffers_count, .range, .int, 1, &counts);
        // Not the memory of a graphics card, which would have to be read back.
        const kinds = [_]u32{library_zig.memory_kinds};
        buffers.choice(pod.Key.buffers_memory, .flags, .int, 1, &kinds);
        var crop: pod.Writer = .{};
        crop.start(.meta, .meta);
        crop.value(pod.Key.meta_kind, .id, &.{library_zig.meta_crop});
        crop.value(pod.Key.meta_size, .int, &.{@sizeOf(library_zig.Region)});
        const params = [_]*const anyopaque{ buffers.finish(), crop.finish() };
        const update = stream.library.pw_stream_update_params;
        if (update(stream.stream.?, &params, params.len) < 0) stream.is_over = true;
    }

    fn on_remove(data: ?*anyopaque, buffer: *Buffer) callconv(.c) void {
        const stream = of(data);
        if (stream.held == buffer) stream.held = null;
    }

    fn on_process(data: ?*anyopaque) callconv(.c) void {
        const stream = of(data);
        const library = &stream.library;
        // It never gives more than there are, and only the newest one is worth showing.
        for (0..64) |_| {
            const buffer = library.pw_stream_dequeue_buffer(stream.stream.?) orelse return;
            const format = stream.format;
            if (format == null or read_frame(format.?, buffer.held) == null) {
                // Only the pointer moved, or it is broken. The last one is still right.
                _ = library.pw_stream_queue_buffer(stream.stream.?, buffer);
                continue;
            }
            stream.give_back();
            stream.held = buffer;
            stream.is_new = true;
        }
    }
};

fn read_format(bytes: []const u8) ?Stream.Format {
    var reader = pod.Reader.init(bytes, .format) orelse return null;
    var pixels: ?Pixels = null;
    var size: [2]u32 = @splat(0);
    while (reader.next()) |property| switch (property.key) {
        pod.Key.pixels => pixels = std.enums.fromInt(Pixels, property.numbers[0]),
        pod.Key.size => size = property.numbers,
        else => {},
    };
    for (size) |side| if (side == 0 or side > side_max) return null;
    return .{ .pixels = pixels orelse return null, .width = size[0], .height = size[1] };
}

/// Null for one with nothing to show, or that says to look outside of its memory.
fn read_frame(format: Stream.Format, held: *const library_zig.Held) ?stdx.VideoFrame {
    if (held.memories_count == 0) return null;
    const memory = &(held.memories orelse return null)[0];
    const bytes = memory.bytes orelse return null;
    const chunk = memory.chunk orelse return null;
    if (chunk.flags & library_zig.chunk_corrupted != 0 or chunk.size == 0) return null;
    if (chunk.stride <= 0) return null;
    const row: u64 = @intCast(chunk.stride);
    if (row < @as(u64, format.width) * 4) return null;
    const last_row = @as(u64, chunk.offset) + row * (format.height - 1);
    if (last_row + @as(u64, format.width) * 4 > memory.size_max) return null;
    const part = seen_part(format, held);
    const start = @as(u64, chunk.offset) + row * part.y + @as(u64, part.x) * 4;
    const plane: stdx.VideoFrame.Plane = .{
        .bytes = bytes[@intCast(start)..@intCast(last_row + @as(u64, format.width) * 4)],
        .row_bytes = @intCast(row),
    };
    return .{ .width = part.width, .height = part.height, .what = switch (format.pixels) {
        .bgrx, .bgra => .{ .bgra = plane },
        .rgbx, .rgba => .{ .rgba = plane },
    } };
}

const Part = struct { x: u32, y: u32, width: u32, height: u32 };

/// Some desktops give a window as a part of a picture that is as large as the screen.
fn seen_part(format: Stream.Format, held: *const library_zig.Held) Part {
    const all: Part = .{ .x = 0, .y = 0, .width = format.width, .height = format.height };
    const metas = held.metas orelse return all;
    for (metas[0..held.metas_count]) |*meta| {
        if (meta.kind != library_zig.meta_crop) continue;
        if (meta.size < @sizeOf(library_zig.Region)) continue;
        const region: *const library_zig.Region = @ptrCast(@alignCast(meta.data orelse continue));
        if (region.x < 0 or region.y < 0 or region.width == 0 or region.height == 0) return all;
        const x: u32 = @intCast(region.x);
        const y: u32 = @intCast(region.y);
        if (x >= format.width or y >= format.height) return all;
        return .{
            .x = x,
            .y = y,
            .width = @min(region.width, format.width - x),
            .height = @min(region.height, format.height - y),
        };
    }
    return all;
}

test "pipewire: a picture is inside of its memory, and a window is a part of it" {
    const expect_equal = std.testing.expectEqual;
    var bytes: [8 * 4 * 4]u8 = undefined;
    for (&bytes, 0..) |*byte, index| byte.* = @intCast(index);
    var chunk: library_zig.Chunk = .{ .offset = 0, .size = bytes.len, .stride = 32, .flags = 0 };
    var memory: library_zig.Memory = .{
        .kind = 2,
        .size_max = bytes.len,
        .bytes = &bytes,
        .chunk = &chunk,
    };
    var region: library_zig.Region = .{ .x = 2, .y = 1, .width = 3, .height = 9 };
    const meta: library_zig.Meta = .{
        .kind = library_zig.meta_crop,
        .size = @sizeOf(library_zig.Region),
        .data = &region,
    };
    var held: library_zig.Held = .{
        .metas_count = 1,
        .memories_count = 1,
        .metas = @ptrCast(&meta),
        .memories = @ptrCast(&memory),
    };
    const format: Stream.Format = .{ .pixels = .bgrx, .width = 8, .height = 4 };
    const part = read_frame(format, &held).?;
    try expect_equal(3, part.width);
    try expect_equal(3, part.height);
    try expect_equal(32 + 8, part.what.bgra.bytes[0]);
    region.width = 0;
    try expect_equal(8, read_frame(format, &held).?.width);
    // With none of them, C has nowhere to point at.
    held.metas = null;
    held.metas_count = 0;
    try expect_equal(8, read_frame(format, &held).?.width);
    held.memories = null;
    try expect_equal(null, read_frame(format, &held));
    held.memories_count = 0;
    try expect_equal(null, read_frame(format, &held));
    held.memories = @ptrCast(&memory);
    held.memories_count = 1;
    const wrong = [_]library_zig.Chunk{
        .{ .offset = 1, .size = 128, .stride = 32, .flags = 0 },
        .{ .offset = 0, .size = 128, .stride = 31, .flags = 0 },
        .{ .offset = 0, .size = 128, .stride = -32, .flags = 0 },
        .{ .offset = 0, .size = 0, .stride = 32, .flags = 0 },
        .{ .offset = 0, .size = 128, .stride = 32, .flags = 1 },
        .{ .offset = std.math.maxInt(u32), .size = 1, .stride = std.math.maxInt(i32), .flags = 0 },
    };
    for (wrong) |one| {
        chunk = one;
        try expect_equal(null, read_frame(format, &held));
    }
}
