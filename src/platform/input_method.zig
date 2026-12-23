//! Writing through an input method, as in Chinese, Japanese and Korean. The desktop puts it between
//! the keyboard and the app: the keys no longer arrive, and instead of them comes what is being
//! composed and, in the end, what was written (ADR 0028).

const std = @import("std");
const wayland = @import("wayland");
const stdx = @import("stdx");
const Event = @import("event.zig").Event;
const EventQueue = @import("event.zig").EventQueue;
const KeyText = @import("input.zig").KeyText;
const Writing = @import("writing.zig").Writing;
const now_ns = @import("wayland.zig").now_ns;
const wl = wayland.client.wl;
const zwp = wayland.client.zwp;
const Composed = stdx.Composed;

comptime {
    // What docs/budgets/phase-5.md counts, with the copy that `Frame` has.
    stdx.assert(@sizeOf(InputMethod) + Composed.size_max <= 4 << 10);
}

const written_max = @import("input.zig").written_max;

pub const InputMethod = struct {
    queue: *EventQueue,
    object: *zwp.TextInputV3,
    /// Without it nothing that is said here counts.
    is_entered: bool = false,
    /// What the desktop knows. Null when nobody writes.
    told: ?Writing = null,
    /// The desktop counts them too, and each answer says which one it had seen.
    commit_count: u32 = 0,
    /// The one that started this session. Answers to the ones before are about another field.
    session_first: u32 = 0,
    /// What the app was told last. Its bytes are here.
    composed: Composed = .{},
    composed_bytes: [Composed.size_max]u8 = undefined,
    /// What has arrived of the next answer. It counts once it is whole.
    next: Next = .{},
    next_composed: [Composed.size_max]u8 = undefined,
    next_written: [written_max]u8 = undefined,

    const Next = struct { composed: Composed = .{}, written_size: u32 = 0 };

    /// Wayland keeps a pointer, so it must be in its place already.
    pub fn listen(method: *InputMethod) void {
        method.object.setListener(*InputMethod, on_text_input, method);
    }

    pub fn deinit(method: *InputMethod) void {
        method.object.destroy();
        method.* = undefined;
    }

    /// Says only what changed, because each time is a message.
    pub fn tell(method: *InputMethod, writing: ?Writing) void {
        if (!method.is_entered or std.meta.eql(method.told, writing)) return;
        const is_same = if (method.told) |before| if (writing) |now|
            before.session == now.session
        else
            false else false;
        if (!is_same) {
            if (method.told != null) {
                method.object.disable();
                method.commit();
            }
            // The app forgot it already.
            method.composed = .{};
            method.next = .{};
        }
        method.told = writing;
        const now = writing orelse return;
        if (!is_same) {
            method.object.enable();
            method.object.setContentType(.{
                .hidden_text = now.is_private,
                .sensitive_data = now.is_private,
            }, if (now.is_private) .password else .normal);
            method.session_first = method.commit_count +% 1;
        }
        const place = now.place;
        method.object.setCursorRectangle(place.x, place.y, place.width, place.height);
        method.commit();
    }

    fn commit(method: *InputMethod) void {
        method.object.commit();
        method.commit_count +%= 1;
    }

    fn on_text_input(_: *zwp.TextInputV3, event: zwp.TextInputV3.Event, method: *InputMethod) void {
        switch (event) {
            .enter => {
                method.is_entered = true;
                method.told = null;
            },
            .leave => {
                method.is_entered = false;
                method.told = null;
                method.next = .{};
                method.show(.{});
            },
            .preedit_string => |given| {
                const text = if (given.text) |text| std.mem.span(text) else "";
                const composed: Composed = .of(text, given.cursor_begin, given.cursor_end);
                const size = composed.text.len;
                @memcpy(method.next_composed[0..size], composed.text);
                method.next.composed = .{
                    .text = method.next_composed[0..size],
                    .caret = composed.caret,
                };
            },
            .commit_string => |given| {
                const text = if (given.text) |text| std.mem.span(text) else "";
                method.next.written_size = 0;
                if (text.len > written_max) {
                    // Half of a text looks right and is not. It may be a secret, so the message
                    // says nothing of it.
                    std.log.warn("an input method wrote too much at once, and it is left out", .{});
                    return;
                }
                @memcpy(method.next_written[0..text.len], text);
                method.next.written_size = @intCast(text.len);
            },
            // Only for an app that says what is around the caret.
            .delete_surrounding_text => {},
            .done => |done| method.finish(done.serial),
        }
    }

    fn finish(method: *InputMethod, serial: u32) void {
        defer method.next = .{};
        if (method.told == null) return;
        // Also true for one that has not been sent yet, which nobody can have seen.
        const age = method.commit_count -% serial;
        if (age > method.commit_count -% method.session_first) return;
        var pieces: KeyText.Pieces = .{
            .rest = method.next_written[0..method.next.written_size],
        };
        while (pieces.next()) |piece| method.push(.{ .input = .{ .text_written = piece } });
        method.show(method.next.composed);
    }

    fn show(method: *InputMethod, composed: Composed) void {
        if (composed.text.len == 0 and method.composed.text.len == 0) return;
        const size = composed.text.len;
        @memcpy(method.composed_bytes[0..size], composed.text);
        method.composed = .{ .text = method.composed_bytes[0..size], .caret = composed.caret };
        method.push(.{ .composed = method.composed });
    }

    fn push(method: *InputMethod, event: Event) void {
        method.queue.push(now_ns(), event);
    }
};
