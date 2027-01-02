//! Everything that an app heard in one run, to do it again without a screen. It is turned on by
//! hand, and it keeps no text from the clipboard nor from a private field (ADR 0027).
//!
//! The bytes are written one by one here, and not as they are in memory, so changing a type does
//! not change the format without anybody noticing.

const std = @import("std");
const platform = @import("platform");
const stdx = @import("stdx");
const WindowIndex = stdx.WindowIndex;
const assert = stdx.assert;

/// Another one is refused. It goes up with any change of what is written here.
pub const version = 15;
/// Of the byte that says who has the edges of a window.
const buttons_shift = 1;
const hidden_shift = 2;
const display_shift = 3;
const magic = "gpuzi recording\n";

/// What became of the frame at the end of a turn of the loop.
pub const Shown = enum(u8) {
    nothing,
    shown,
    lost,
    /// It would have changed nothing, and the app heard that it was taken (ADR 0150).
    same,
};

/// Before each thing that is written. The numbers are part of the format.
const Kind = enum(u8) {
    turn_end = 0,
    geometry = 1,
    frame_taken = 2,
    close_requested = 3,
    message = 4,
    time_of_day = 5,
    time_passed = 6,
    composed = 7,
    popups_changed = 8,
    desktop = 9,
    asked = 10,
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
    text_written = 28,
    modifiers_changed = 29,
    finger_pressed = 30,
    finger_moved = 31,
    finger_released = 32,
    finger_cancelled = 33,
    pinched = 34,
    caps_lock_changed = 35,
    pushed = 36,
    quit_requested = 37,
    slid = 38,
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
    /// What is held, and what the recording says of it. In a private field it does not say when
    /// shift is, because that tells which letters are capital ones.
    held: stdx.Modifiers = .{},
    held_written: stdx.Modifiers = .{},

    const keys_max = 768;
    pub const size_min = 64;

    pub fn init(
        allocator: std.mem.Allocator,
        bytes_max: u32,
    ) std.mem.Allocator.Error!Recording {
        assert(bytes_max >= size_min);
        return .{ .bytes = try stdx.reserve(allocator, u8, bytes_max) };
    }

    pub fn deinit(recording: *Recording, allocator: std.mem.Allocator) void {
        stdx.release(allocator, recording.bytes);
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
            // Whoever does this again gets only what that same run copied, and nothing that was
            // dragged from another program.
            .clipboard, .drop => return,
            .composed => |composed| if (is_private) {
                const letters: [stdx.Composed.size_max]u8 = @splat('x');
                const count: u32 = @intCast(count_letters(composed.text));
                return recording.write(entry.time_ns, entry.window, .{ .composed = .{
                    .text = letters[0..count],
                    .caret = .{ .start = count, .end = count },
                } });
            },
            .input => |input| {
                recording.tell_held(entry, input, is_private);
                if (recording.hide(entry, input, is_private)) return;
            },
            else => {},
        }
        recording.write(entry.time_ns, entry.window, entry.event);
    }

    /// A click with shift is the same when it is done again, wherever shift was pressed. What is
    /// written in a private field is not told from what is written without it.
    fn tell_held(
        recording: *Recording,
        entry: platform.Entry,
        input: platform.Input,
        is_private: bool,
    ) void {
        var wanted = recording.held;
        switch (input) {
            .modifiers_changed => |modifiers| {
                recording.held = modifiers;
                wanted = modifiers;
                if (!is_private) {
                    recording.held_written = modifiers;
                    return;
                }
                wanted.shift = false;
            },
            .key_pressed, .key_repeated, .key_released, .text_written => {
                if (is_private) wanted.shift = false;
            },
            .focus_lost => {
                recording.held = .{};
                recording.held_written = .{};
                return;
            },
            .reset => |reset| {
                recording.held = reset.modifiers;
                recording.held_written = reset.modifiers;
                if (is_private) recording.held_written.shift = false;
                return;
            },
            // These do something else with shift.
            .button_pressed, .scrolled => {},
            else => if (is_private) return,
        }
        if (wanted == recording.held_written) return;
        recording.held_written = wanted;
        const changed: platform.Input = .{ .modifiers_changed = wanted };
        recording.write(entry.time_ns, entry.window, .{ .input = changed });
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
        entry: platform.Entry,
        input: platform.Input,
        is_private: bool,
    ) bool {
        const time_ns = entry.time_ns;
        const window = entry.window;
        switch (input) {
            .key_pressed, .key_repeated => |press| {
                // Those that move or erase say nothing of the text.
                const is_letter = press.text.size > 0 or press.stroke == null;
                if (!is_private or !is_letter) return false;
                if (@backingInt(press.key) < keys_max) {
                    recording.hidden.set(@backingInt(press.key));
                }
                const text = hidden_text(&press.text);
                if (text.size == 0) return true;
                const key: platform.Key = @fromBackingInt(0);
                const pressed: platform.KeyPress = .{ .key = key, .text = text };
                recording.write(time_ns, window, .{ .input = .{ .key_pressed = pressed } });
                recording.write(time_ns, window, .{ .input = .{ .key_released = key } });
                return true;
            },
            .key_released => |key| {
                const code = @backingInt(key);
                if (code >= keys_max or !recording.hidden.isSet(code)) return false;
                recording.hidden.unset(code);
                return true;
            },
            .text_written => |text| {
                if (!is_private) return false;
                const written: platform.Input = .{ .text_written = hidden_text(&text) };
                recording.write(time_ns, window, .{ .input = written });
                return true;
            },
            // `tell_held` wrote what may be said.
            .modifiers_changed => return is_private,
            .reset => |reset| {
                recording.hidden = .empty;
                if (!is_private or !reset.modifiers.shift) return false;
                var told = reset;
                told.modifiers.shift = false;
                recording.write(time_ns, window, .{ .input = .{ .reset = told } });
                return true;
            },
            .focus_lost => recording.hidden = .empty,
            else => {},
        }
        return false;
    }

    fn write(recording: *Recording, time_ns: u64, window: WindowIndex, event: platform.Event) void {
        assert(time_ns >= recording.time_last_ns);
        assert(window.index() < platform.windows_max);
        const before = recording.start_one() orelse return;
        recording.put(u8, @backingInt(kind_of(event)));
        recording.put(u64, time_ns - recording.time_last_ns);
        recording.put(u8, window.index());
        switch (event) {
            .geometry => |geometry| recording.put_geometry(geometry),
            .frame_taken, .time_passed, .popups_changed => {},
            .close_requested, .quit_requested => {},
            .clipboard, .drop => unreachable,
            .input => |input| recording.put_input(input),
            .message => |message| {
                recording.put(u8, message.channel.index());
                recording.put(u8, @backingInt(message.what));
                recording.put(u32, @intCast(message.bytes.len));
                recording.put_bytes(message.bytes);
            },
            .time_of_day => |seconds| recording.put(u64, seconds),
            .desktop => |news| recording.put_news(news),
            .asked => |asked| {
                recording.put(u8, asked.window.index());
                recording.put(u8, @backingInt(asked.what));
                recording.put(u32, asked.node);
                recording.put(u64, asked.made);
                recording.put(u32, asked.start);
                recording.put(u32, asked.end);
                recording.put(u32, @bitCast(asked.value));
            },
            .composed => |composed| {
                recording.put(u32, @intCast(composed.text.len));
                recording.put_bytes(composed.text);
                recording.put(u8, @intFromBool(composed.caret != null));
                if (composed.caret) |caret| {
                    recording.put(u32, caret.start);
                    recording.put(u32, caret.end);
                }
            },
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
            .finger_pressed, .finger_moved => |point| recording.put_point(point),
            .pointer_left, .focus_gained, .focus_lost => {},
            .finger_released, .finger_cancelled => {},
            .button_pressed, .button_released => |button| recording.put(u32, @backingInt(button)),
            .key_released => |key| recording.put(u32, @backingInt(key)),
            .key_pressed, .key_repeated => |press| {
                recording.put(u32, @backingInt(press.key));
                recording.put(u8, @intFromBool(press.stroke != null));
                if (press.stroke) |stroke| {
                    recording.put(u32, @backingInt(stroke.symbol));
                    recording.put(u8, @bitCast(stroke.modifiers));
                }
                recording.put_text(&press.text);
            },
            .text_written => |text| recording.put_text(&text),
            .modifiers_changed => |held| recording.put(u8, @bitCast(held)),
            .caps_lock_changed => |is_on| recording.put(u8, @intFromBool(is_on)),
            .pinched => |pinch| {
                recording.put(u8, @backingInt(pinch.what));
                recording.put(u32, @bitCast(pinch.scale));
            },
            .slid => |what| recording.put(u8, @backingInt(what)),
            .pushed => |push| {
                recording.put(u8, @backingInt(push.depth));
                recording.put(u32, @bitCast(push.amount));
            },
            .reset => |reset| {
                recording.put(u32, reset.lost_count);
                recording.put(u8, @intFromBool(reset.focused));
                recording.put(u8, @intFromBool(reset.pointer != null));
                if (reset.pointer) |point| recording.put_point(point);
                recording.put(u8, reset.pointer_window.index());
                recording.put(u8, reset.focus_window.index());
                recording.put(u8, @bitCast(reset.modifiers));
                recording.put(u8, @intFromBool(reset.caps_lock));
            },
        }
    }

    fn put_news(recording: *Recording, news: platform.DesktopNews) void {
        recording.put(u8, @backingInt(std.meta.activeTag(news)));
        switch (news) {
            .color_scheme => |scheme| recording.put(u8, @backingInt(scheme)),
            .reduces_motion, .sleeps, .saves_power => |is_so| {
                recording.put(u8, @intFromBool(is_so));
            },
            .text_scale => |scale| recording.put(u32, @bitCast(scale)),
            .title_buttons => |buttons| for (buttons.left ++ buttons.right) |button| {
                recording.put(u8, @backingInt(button));
            },
            .heat => |heat| recording.put(u8, @backingInt(heat)),
            .notice_access => |access| recording.put(u8, @backingInt(access)),
            .keyboard_layout => |name| recording.put_short(name),
            .menu => |action| {
                recording.put(u64, action.group);
                recording.put(u16, action.value);
            },
            .links => |links| {
                recording.put(u32, @intCast(links.len));
                recording.put_bytes(links);
            },
            .tray => |tray| recording.put(u64, @bitCast(tray)),
            .global_shortcut => |said| {
                recording.put(u64, @bitCast(said.news));
                recording.put_short(said.keys);
            },
            .display => |display| {
                recording.put(u8, display.number);
                recording.put_short(display.told);
            },
            .secret => |secret| {
                recording.put(u8, @backingInt(secret.answer));
                recording.put(u32, @intCast(secret.told.len));
                // How long it was, and not what it said: a recording is sent to other people.
                for (secret.told) |byte| recording.put(u8, if (byte == 0) 0 else '*');
            },
            // Not the picture, which may show anything.
            .screen => |screen| {
                recording.put(u8, @backingInt(screen.what));
                recording.put(u8, screen.video);
                recording.put(u16, screen.width);
                recording.put(u16, screen.height);
            },
            .files => |files| {
                recording.put(u8, files.window.index());
                recording.put(u8, @backingInt(files.answer));
                recording.put(u32, @intCast(files.paths.len));
                recording.put_bytes(files.paths);
            },
            .notice => |notice| {
                recording.put(u32, notice.ticket);
                recording.put(u8, @backingInt(notice.what));
                recording.put(u8, notice.button);
            },
        }
    }

    /// Up to 255 bytes.
    fn put_short(recording: *Recording, bytes: []const u8) void {
        recording.put(u8, @intCast(bytes.len));
        recording.put_bytes(bytes);
    }

    fn put_text(recording: *Recording, text: *const platform.KeyText) void {
        // Which part of a longer text it is goes in the bits that its size leaves, and a whole one
        // is written as it always was.
        recording.put(u8, text.size | @as(u8, @backingInt(text.part)) << part_shift);
        recording.put_bytes(text.slice());
    }

    fn put_geometry(recording: *Recording, geometry: platform.Geometry) void {
        recording.put(u32, geometry.size.width);
        recording.put(u32, geometry.size.height);
        recording.put(u32, geometry.scale_120);
        const state = geometry.state;
        recording.put(u8, @intFromBool(state.is_maximized));
        recording.put(u8, @intFromBool(state.is_full_screen));
        recording.put(u8, @intFromBool(state.has_title_bar));
        // What few windows have is a bit of this one, and what it says goes after it. A window
        // without any of it is written as it always was.
        const buttons = state.system_buttons;
        const has_buttons = buttons.width > 0 or buttons.height > 0;
        const edges: u8 = @intFromBool(state.has_own_edges);
        recording.put(u8, edges | @as(u8, @intFromBool(has_buttons)) << buttons_shift |
            @as(u8, @intFromBool(state.is_hidden)) << hidden_shift |
            @as(u8, @intFromBool(state.display != null)) << display_shift);
        if (state.display) |display| recording.put(u8, display);
        if (!has_buttons) return;
        recording.put(u32, buttons.width);
        recording.put(u32, buttons.height);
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

/// As many as there are, and none of them.
fn hidden_text(text: *const platform.KeyText) platform.KeyText {
    const letters: [platform.KeyText.size_max]u8 = @splat('x');
    var result = platform.KeyText.of(letters[0..count_letters(text.slice())]).?;
    result.part = text.part;
    return result;
}

const part_shift = 6;

comptime {
    assert(platform.KeyText.size_max < 1 << part_shift);
}

fn count_letters(text: []const u8) usize {
    return std.unicode.utf8CountCodepoints(text) catch text.len;
}

fn kind_of(event: platform.Event) Kind {
    return switch (event) {
        .clipboard, .drop => unreachable,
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
        const which = try reader.window();
        const read = try reader.event(kind);
        return .{ .entry = .{ .time_ns = time_ns, .event = read, .window = which } };
    }

    fn event(reader: *Reader, kind: Kind) LoadError!platform.Event {
        return switch (kind) {
            .turn_end => unreachable,
            .geometry => .{ .geometry = try reader.geometry() },
            .frame_taken => .frame_taken,
            .popups_changed => .popups_changed,
            .close_requested => .close_requested,
            .quit_requested => .quit_requested,
            .time_passed => .time_passed,
            .time_of_day => .{ .time_of_day = try reader.int(u64) },
            .desktop => .{ .desktop = try reader.news() },
            .asked => .{ .asked = .{
                .window = try reader.window(),
                .what = try reader.option(platform.Asked.What),
                .node = try reader.int(u32),
                .made = try reader.int(u64),
                .start = try reader.int(u32),
                .end = try reader.int(u32),
                .value = @bitCast(try reader.int(u32)),
            } },
            .message => {
                const channel = try reader.int(u8);
                const what = std.enums.fromInt(platform.ChannelNews, try reader.int(u8)) orelse
                    return error.Broken;
                const bytes = try reader.take(try reader.int(u32));
                return .{ .message = .{ .channel = .of(channel), .what = what, .bytes = bytes } };
            },
            .composed => .{ .composed = try reader.composed() },
            else => .{ .input = try reader.input(kind) },
        };
    }

    fn news(reader: *Reader) LoadError!platform.DesktopNews {
        const Tag = std.meta.Tag(platform.DesktopNews);
        return switch (try reader.option(Tag)) {
            .color_scheme => .{ .color_scheme = try reader.option(stdx.ColorScheme) },
            .reduces_motion => .{ .reduces_motion = try reader.flag() },
            .sleeps => .{ .sleeps = try reader.flag() },
            .saves_power => .{ .saves_power = try reader.flag() },
            .text_scale => {
                const scale: f32 = @bitCast(try reader.int(u32));
                if (!std.math.isFinite(scale) or scale <= 0) return error.Broken;
                return .{ .text_scale = scale };
            },
            .title_buttons => {
                var buttons: [6]stdx.TitleButtons.Button = undefined;
                for (&buttons) |*button| button.* = try reader.option(stdx.TitleButtons.Button);
                return .{ .title_buttons = .{ .left = buttons[0..3].*, .right = buttons[3..].* } };
            },
            .heat => .{ .heat = try reader.option(stdx.Heat) },
            .notice_access => .{ .notice_access = try reader.option(stdx.NoticeAccess) },
            .keyboard_layout => .{ .keyboard_layout = try reader.short() },
            .menu => .{ .menu = .{
                .group = try reader.int(u64),
                .value = try reader.int(u16),
            } },
            .links => .{ .links = try reader.links() },
            .tray => .{ .tray = try reader.number_of(stdx.TrayNews) },
            .global_shortcut => .{ .global_shortcut = .{
                .news = try reader.number_of(stdx.GlobalShortcutNews),
                .keys = try reader.short(),
            } },
            .display => {
                const number = try reader.int(u8);
                const told = try reader.short();
                if (told.len > 0 and stdx.Display.parse(told) == null) return error.Broken;
                return .{ .display = .{ .number = number, .told = told } };
            },
            .secret => {
                const answer = try reader.option(stdx.SecretAnswer);
                const told = try reader.take(try reader.int(u32));
                if (told.len > stdx.secret_told_max) return error.Broken;
                return .{ .secret = .{ .answer = answer, .told = told } };
            },
            .screen => .{ .screen = .{
                .what = try reader.option(stdx.ScreenNews.What),
                .video = std.math.cast(stdx.VideoIndex, try reader.int(u8)) orelse
                    return error.Broken,
                .width = try reader.int(u16),
                .height = try reader.int(u16),
            } },
            .files => {
                const which = try reader.window();
                const answer = try reader.option(stdx.FilesAnswer);
                const paths = try reader.take(try reader.int(u32));
                return .{ .files = .{ .window = which, .answer = answer, .paths = paths } };
            },
            .notice => .{ .notice = .{
                .ticket = try reader.int(u32),
                .what = try reader.option(@FieldType(stdx.NoticeNews, "what")),
                .button = try reader.int(u8),
            } },
        };
    }

    fn links(reader: *Reader) LoadError![]const u8 {
        const bytes = try reader.take(try reader.int(u32));
        return if (bytes.len > platform.links_size_max) error.Broken else bytes;
    }

    /// News that are one number, which starts with what they say.
    fn number_of(reader: *Reader, comptime News: type) LoadError!News {
        const number = try reader.int(u64);
        _ = std.enums.fromInt(News.What, @as(u8, @truncate(number))) orelse return error.Broken;
        return @bitCast(number);
    }

    fn short(reader: *Reader) LoadError![]const u8 {
        return reader.take(try reader.int(u8));
    }

    fn option(reader: *Reader, comptime Option: type) LoadError!Option {
        return std.enums.fromInt(Option, try reader.int(u8)) orelse error.Broken;
    }

    fn composed(reader: *Reader) LoadError!stdx.Composed {
        const bytes = try reader.take(try reader.int(u32));
        if (bytes.len > stdx.Composed.size_max) return error.Broken;
        if (!try reader.flag()) return .{ .text = bytes, .caret = null };
        const start = try reader.int(u32);
        const end = try reader.int(u32);
        if (start > end or end > bytes.len) return error.Broken;
        return .{ .text = bytes, .caret = .{ .start = start, .end = end } };
    }

    fn input(reader: *Reader, kind: Kind) LoadError!platform.Input {
        return switch (kind) {
            .pointer_entered => .{ .pointer_entered = try reader.point() },
            .pointer_moved => .{ .pointer_moved = try reader.point() },
            .scrolled => .{ .scrolled = try reader.point() },
            .pointer_left => .pointer_left,
            .finger_pressed => .{ .finger_pressed = try reader.point() },
            .finger_moved => .{ .finger_moved = try reader.point() },
            .finger_released => .finger_released,
            .finger_cancelled => .finger_cancelled,
            .focus_gained => .focus_gained,
            .focus_lost => .focus_lost,
            .button_pressed => .{ .button_pressed = @fromBackingInt(try reader.int(u32)) },
            .button_released => .{ .button_released = @fromBackingInt(try reader.int(u32)) },
            .key_released => .{ .key_released = @fromBackingInt(try reader.int(u32)) },
            .key_pressed => .{ .key_pressed = try reader.press() },
            .key_repeated => .{ .key_repeated = try reader.press() },
            .text_written => .{ .text_written = try reader.text() },
            .modifiers_changed => .{ .modifiers_changed = try reader.modifiers() },
            .caps_lock_changed => .{ .caps_lock_changed = try reader.flag() },
            .pinched => .{ .pinched = .{
                .what = try reader.option(platform.Pinch.What),
                .scale = @bitCast(try reader.int(u32)),
            } },
            .slid => .{ .slid = try reader.option(stdx.Slide) },
            .pushed => .{ .pushed = .{
                .depth = try reader.option(platform.Push.Depth),
                .amount = @bitCast(try reader.int(u32)),
            } },
            .reset => .{ .reset = .{
                .lost_count = try reader.int(u32),
                .focused = try reader.flag(),
                .pointer = if (try reader.flag()) try reader.point() else null,
                .pointer_window = try reader.window(),
                .focus_window = try reader.window(),
                .modifiers = try reader.modifiers(),
                .caps_lock = try reader.flag(),
            } },
            else => unreachable,
        };
    }

    /// Only the four that there are.
    fn modifiers(reader: *Reader) LoadError!stdx.Modifiers {
        const bits = try reader.int(u8);
        if (bits >= 1 << 4) return error.Broken;
        return @bitCast(bits);
    }

    fn window(reader: *Reader) LoadError!WindowIndex {
        const number = try reader.int(u8);
        return if (number < platform.windows_max) .of(number) else error.Broken;
    }

    fn press(reader: *Reader) LoadError!platform.KeyPress {
        const key: platform.Key = @fromBackingInt(try reader.int(u32));
        const stroke: ?stdx.Stroke = if (try reader.flag()) .{
            .symbol = @fromBackingInt(try reader.int(u32)),
            .modifiers = @bitCast(try reader.int(u8)),
        } else null;
        return .{ .key = key, .stroke = stroke, .text = try reader.text() };
    }

    fn text(reader: *Reader) LoadError!platform.KeyText {
        const said = try reader.int(u8);
        const bytes = try reader.take(said & (1 << part_shift) - 1);
        var result = platform.KeyText.of(bytes) orelse return error.Broken;
        result.part = @fromBackingInt(@as(u2, @intCast(said >> part_shift)));
        return result;
    }

    /// As a window would give it.
    fn geometry(reader: *Reader) LoadError!platform.Geometry {
        var found: platform.Geometry = .{
            .size = .{ .width = try reader.int(u32), .height = try reader.int(u32) },
            .scale_120 = try reader.int(u32),
            .state = .{
                .is_maximized = try reader.flag(),
                .is_full_screen = try reader.flag(),
                .has_title_bar = try reader.flag(),
            },
        };
        const last = try reader.int(u8);
        if (last >> display_shift + 1 != 0) return error.Broken;
        found.state.has_own_edges = last & 1 != 0;
        found.state.is_hidden = last >> hidden_shift & 1 != 0;
        if (last >> display_shift & 1 != 0) {
            const number = try reader.int(u8);
            if (number >= stdx.displays_max) return error.Broken;
            found.state.display = number;
        }
        if (last >> buttons_shift & 1 != 0) {
            const width = try reader.int(u32);
            const height = try reader.int(u32);
            // Not larger than a window, and never written when there are none.
            const larger = @max(width, height);
            if (larger == 0 or larger > platform.Geometry.side_max) return error.Broken;
            found.state.system_buttons = .{ .width = width, .height = height };
        }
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
