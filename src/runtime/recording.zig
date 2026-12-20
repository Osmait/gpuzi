//! Everything that an app heard in one run, to do it again without a screen. It is turned on by
//! hand, and it keeps no text from the clipboard nor from a private field (ADR 0027).
//!
//! The bytes are written one by one here, and not as they are in memory, so changing a type does
//! not change the format without anybody noticing.

const std = @import("std");
const platform = @import("platform");
const stdx = @import("stdx");
const assert = stdx.assert;

/// Another one is refused. It goes up with any change of what is written here.
pub const version = 1;
const magic = "gpuzi recording\n";

/// What became of the frame at the end of a turn of the loop.
pub const Shown = enum(u8) { nothing, shown, lost };

/// Before each thing that is written. The numbers are part of the format.
const Kind = enum(u8) {
    turn_end = 0,
    geometry = 1,
    frame_taken = 2,
    close_requested = 3,
    message = 4,
    time_of_day = 5,
    time_passed = 6,
    pointer_entered = 16,
    pointer_moved = 17,
    pointer_left = 18,
    button_pressed = 19,
    button_released = 20,
    scrolled = 21,
    focus_gained = 22,
    focus_lost = 23,
    key_pressed = 24,
    key_repeated = 25,
    key_released = 26,
    reset = 27,
};

/// What is being recorded. All its room is reserved before the app starts.
pub const Recording = struct {
    bytes: []u8,
    size: u32 = 0,
    /// It is full. What came before is whole, and can be done again.
    is_cut: bool = false,
    time_last_ns: u64 = 0,
    /// Something was written since the last end of a turn.
    has_news: bool = false,
    /// Those that went down in a private field. Letting them go would say which ones they were.
    hidden: std.StaticBitSet(keys_max) = .empty,

    const keys_max = 768;
    pub const size_min = 64;

    pub fn init(
        allocator: std.mem.Allocator,
        bytes_max: u32,
    ) std.mem.Allocator.Error!Recording {
        assert(bytes_max >= size_min);
        return .{ .bytes = try allocator.alloc(u8, bytes_max) };
    }

    pub fn deinit(recording: *Recording, allocator: std.mem.Allocator) void {
        allocator.free(recording.bytes);
        recording.* = undefined;
    }

    /// For a file. Good at any moment, also in the middle of a turn that went wrong.
    pub fn contents(recording: *const Recording) []const u8 {
        return recording.bytes[0..recording.size];
    }

    /// Another run. The last one is forgotten.
    pub fn start(recording: *Recording, geometry: platform.Geometry) void {
        recording.* = .{ .bytes = recording.bytes };
        recording.put_bytes(magic);
        recording.put(u32, version);
        recording.put_geometry(geometry);
        assert(!recording.is_cut);
    }

    /// What the app is about to hear. With `is_private`, the one with the focus is a private field.
    pub fn add(recording: *Recording, entry: platform.Entry, is_private: bool) void {
        switch (entry.event) {
            // Whoever does this again gets only what that same run copied.
            .clipboard => return,
            .input => |input| if (recording.hide(entry.time_ns, input, is_private)) return,
            else => {},
        }
        recording.write(entry.time_ns, entry.event);
    }

    /// Turns without anything are left out, because repeating them changes nothing.
    pub fn end_turn(recording: *Recording, shown: Shown) void {
        if (!recording.has_news and shown == .nothing) return;
        recording.has_news = false;
        const before = recording.start_one() orelse return;
        recording.put(u8, @backingInt(Kind.turn_end));
        recording.put(u8, @backingInt(shown));
        recording.end_one(before);
    }

    /// True when the key is not to be written. For letters there is an `x` instead, pressed and let
    /// go, so that the text has the same length.
    fn hide(
        recording: *Recording,
        time_ns: u64,
        input: platform.Input,
        is_private: bool,
    ) bool {
        switch (input) {
            .key_pressed, .key_repeated => |press| {
                // Those that move or erase say nothing of the text.
                const is_letter = press.text.size > 0 or press.stroke == null;
                if (!is_private or !is_letter) return false;
                if (@backingInt(press.key) < keys_max) {
                    recording.hidden.set(@backingInt(press.key));
                }
                const text = press.text.slice();
                const count = std.unicode.utf8CountCodepoints(text) catch text.len;
                if (count == 0) return true;
                const letters: [platform.KeyText.size_max]u8 = @splat('x');
                const key: platform.Key = @fromBackingInt(0);
                recording.write(time_ns, .{ .input = .{ .key_pressed = .{
                    .key = key,
                    .text = platform.KeyText.of(letters[0..count]).?,
                } } });
                recording.write(time_ns, .{ .input = .{ .key_released = key } });
                return true;
            },
            .key_released => |key| {
                const code = @backingInt(key);
                if (code >= keys_max or !recording.hidden.isSet(code)) return false;
                recording.hidden.unset(code);
                return true;
            },
            .focus_lost, .reset => recording.hidden = .empty,
            else => {},
        }
        return false;
    }

    fn write(recording: *Recording, time_ns: u64, event: platform.Event) void {
        assert(time_ns >= recording.time_last_ns);
        const before = recording.start_one() orelse return;
        recording.put(u8, @backingInt(kind_of(event)));
        recording.put(u64, time_ns - recording.time_last_ns);
        switch (event) {
            .geometry => |geometry| recording.put_geometry(geometry),
            .frame_taken, .close_requested, .time_passed => {},
            .clipboard => unreachable,
            .input => |input| recording.put_input(input),
            .message => |message| {
                recording.put(u8, message.channel);
                recording.put(u8, @backingInt(message.what));
                recording.put(u32, @intCast(message.bytes.len));
                recording.put_bytes(message.bytes);
            },
            .time_of_day => |seconds| recording.put(u64, seconds),
        }
        recording.end_one(before);
        if (recording.is_cut) return;
        recording.time_last_ns = time_ns;
        recording.has_news = true;
    }

    /// Null when it is full already.
    fn start_one(recording: *Recording) ?u32 {
        return if (recording.is_cut) null else recording.size;
    }

    /// One that did not fit goes away whole.
    fn end_one(recording: *Recording, before: u32) void {
        if (recording.is_cut) recording.size = before;
    }

    fn put_input(recording: *Recording, input: platform.Input) void {
        switch (input) {
            .pointer_entered, .pointer_moved, .scrolled => |point| recording.put_point(point),
            .pointer_left, .focus_gained, .focus_lost => {},
            .button_pressed, .button_released => |button| recording.put(u32, @backingInt(button)),
            .key_released => |key| recording.put(u32, @backingInt(key)),
            .key_pressed, .key_repeated => |press| {
                recording.put(u32, @backingInt(press.key));
                recording.put(u8, @intFromBool(press.stroke != null));
                if (press.stroke) |stroke| {
                    recording.put(u32, @backingInt(stroke.symbol));
                    recording.put(u8, @bitCast(stroke.modifiers));
                }
                recording.put(u8, press.text.size);
                recording.put_bytes(press.text.slice());
            },
            .reset => |reset| {
                recording.put(u32, reset.lost_count);
                recording.put(u8, @intFromBool(reset.focused));
                recording.put(u8, @intFromBool(reset.pointer != null));
                if (reset.pointer) |point| recording.put_point(point);
            },
        }
    }

    fn put_geometry(recording: *Recording, geometry: platform.Geometry) void {
        recording.put(u32, geometry.size.width);
        recording.put(u32, geometry.size.height);
        recording.put(u32, geometry.scale_120);
    }

    fn put_point(recording: *Recording, point: platform.Point) void {
        recording.put(u32, @bitCast(point.x));
        recording.put(u32, @bitCast(point.y));
    }

    fn put(recording: *Recording, comptime Int: type, value: Int) void {
        var bytes: [@sizeOf(Int)]u8 = undefined;
        std.mem.writeInt(Int, &bytes, value, .little);
        recording.put_bytes(&bytes);
    }

    fn put_bytes(recording: *Recording, bytes: []const u8) void {
        if (bytes.len > recording.bytes.len - recording.size) recording.is_cut = true;
        if (recording.is_cut) return;
        @memcpy(recording.bytes[recording.size..][0..bytes.len], bytes);
        recording.size += @intCast(bytes.len);
    }
};

fn kind_of(event: platform.Event) Kind {
    return switch (event) {
        .clipboard => unreachable,
        .input => |input| switch (input) {
            inline else => |_, tag| @field(Kind, @tagName(tag)),
        },
        inline else => |_, tag| @field(Kind, @tagName(tag)),
    };
}

pub const LoadError = error{
    /// It does not start as a recording does.
    NotRecording,
    /// Made by another version of gpuzi.
    OtherVersion,
    /// It ends in the middle of something.
    Cut,
    /// It says something that nobody writes.
    Broken,
};

/// A recording that was looked at from start to end, so using it cannot fail. The bytes have to
/// stay.
pub const Loaded = struct {
    geometry: platform.Geometry,
    turns: Reader,

    pub fn load(bytes: []const u8) LoadError!Loaded {
        var reader: Reader = .{ .bytes = bytes };
        const start = reader.take(magic.len) catch return error.NotRecording;
        if (!std.mem.eql(u8, start, magic)) return error.NotRecording;
        if (try reader.int(u32) != version) return error.OtherVersion;
        const geometry = try reader.geometry();
        const loaded: Loaded = .{ .geometry = geometry, .turns = reader };
        while (try reader.next()) |_| {}
        return loaded;
    }
};

pub const Step = union(enum) { entry: platform.Entry, turn_end: Shown };

pub const Reader = struct {
    bytes: []const u8,
    position: u32 = 0,
    time_last_ns: u64 = 0,

    /// Null at the end.
    pub fn next(reader: *Reader) LoadError!?Step {
        if (reader.position == reader.bytes.len) return null;
        const kind = std.enums.fromInt(Kind, try reader.int(u8)) orelse return error.Broken;
        if (kind == .turn_end) {
            const number = try reader.int(u8);
            return .{ .turn_end = std.enums.fromInt(Shown, number) orelse return error.Broken };
        }
        const passed_ns = try reader.int(u64);
        const time_ns = std.math.add(u64, reader.time_last_ns, passed_ns) catch
            return error.Broken;
        reader.time_last_ns = time_ns;
        return .{ .entry = .{ .time_ns = time_ns, .event = try reader.event(kind) } };
    }

    fn event(reader: *Reader, kind: Kind) LoadError!platform.Event {
        return switch (kind) {
            .turn_end => unreachable,
            .geometry => .{ .geometry = try reader.geometry() },
            .frame_taken => .frame_taken,
            .close_requested => .close_requested,
            .time_passed => .time_passed,
            .time_of_day => .{ .time_of_day = try reader.int(u64) },
            .message => {
                const channel = try reader.int(u8);
                const what = std.enums.fromInt(platform.Arrival, try reader.int(u8)) orelse
                    return error.Broken;
                const bytes = try reader.take(try reader.int(u32));
                return .{ .message = .{ .channel = channel, .what = what, .bytes = bytes } };
            },
            else => .{ .input = try reader.input(kind) },
        };
    }

    fn input(reader: *Reader, kind: Kind) LoadError!platform.Input {
        return switch (kind) {
            .pointer_entered => .{ .pointer_entered = try reader.point() },
            .pointer_moved => .{ .pointer_moved = try reader.point() },
            .scrolled => .{ .scrolled = try reader.point() },
            .pointer_left => .pointer_left,
            .focus_gained => .focus_gained,
            .focus_lost => .focus_lost,
            .button_pressed => .{ .button_pressed = @fromBackingInt(try reader.int(u32)) },
            .button_released => .{ .button_released = @fromBackingInt(try reader.int(u32)) },
            .key_released => .{ .key_released = @fromBackingInt(try reader.int(u32)) },
            .key_pressed => .{ .key_pressed = try reader.press() },
            .key_repeated => .{ .key_repeated = try reader.press() },
            .reset => .{ .reset = .{
                .lost_count = try reader.int(u32),
                .focused = try reader.flag(),
                .pointer = if (try reader.flag()) try reader.point() else null,
            } },
            else => unreachable,
        };
    }

    fn press(reader: *Reader) LoadError!platform.KeyPress {
        const key: platform.Key = @fromBackingInt(try reader.int(u32));
        const stroke: ?stdx.Stroke = if (try reader.flag()) .{
            .symbol = @fromBackingInt(try reader.int(u32)),
            .modifiers = @bitCast(try reader.int(u8)),
        } else null;
        const text = try reader.take(try reader.int(u8));
        return .{
            .key = key,
            .stroke = stroke,
            .text = platform.KeyText.of(text) orelse return error.Broken,
        };
    }

    /// As a window would give it.
    fn geometry(reader: *Reader) LoadError!platform.Geometry {
        const found: platform.Geometry = .{
            .size = .{ .width = try reader.int(u32), .height = try reader.int(u32) },
            .scale_120 = try reader.int(u32),
        };
        const bounded = found.bounded() orelse return error.Broken;
        return if (std.meta.eql(found, bounded)) found else error.Broken;
    }

    fn point(reader: *Reader) LoadError!platform.Point {
        const x: f32 = @bitCast(try reader.int(u32));
        const y: f32 = @bitCast(try reader.int(u32));
        return .{ .x = x, .y = y };
    }

    fn flag(reader: *Reader) LoadError!bool {
        return switch (try reader.int(u8)) {
            0 => false,
            1 => true,
            else => error.Broken,
        };
    }

    fn int(reader: *Reader, comptime Int: type) LoadError!Int {
        const bytes = try reader.take(@sizeOf(Int));
        return std.mem.readInt(Int, bytes[0..@sizeOf(Int)], .little);
    }

    fn take(reader: *Reader, size: u64) LoadError![]const u8 {
        if (size > reader.bytes.len - reader.position) return error.Cut;
        defer reader.position += @intCast(size);
        return reader.bytes[reader.position..][0..@intCast(size)];
    }
};
