//! Dead keys and input methods on a Mac. The system reads the keys of whoever writes and calls the
//! view back: this is being composed, this was written, or this key is a command like any other.
//! The app hears the same as on Linux.
//!
//! What the system asks for is answered at once from here, because the app only knows what is
//! being composed after its next turn.

const std = @import("std");
const stdx = @import("stdx");
const Composed = stdx.Composed;
const Event = @import("../event.zig").Event;
const EventQueue = @import("../event.zig").EventQueue;
const Id = objc.Id;
const KeyText = @import("../input.zig").KeyText;
const MacPopups = @import("popups.zig").MacPopups;
const MacWindow = @import("window.zig").MacWindow;
const Selector = objc.Selector;
const Writing = @import("../writing.zig").Writing;
const now_ns = @import("../clock.zig").now_ns;
const objc = stdx.objc;
const send = objc.send;
const units_of = stdx.units_of;
const written_max = @import("../input.zig").written_max;
const assert = stdx.assert;

extern const NSAllRomanInputSourcesLocaleIdentifier: Id;

const not_found: u64 = std.math.maxInt(i64);

/// Counts in units of UTF-16, as every text of the system.
pub const Range = extern struct {
    location: u64,
    length: u64,

    pub const none: Range = .{ .location = not_found, .length = 0 };
};

/// Always the one of a `MacWindow`, whose wait it ends.
pub const InputMethod = struct {
    queue: *EventQueue,
    /// The one with the focus of the keyboard. Its context is who speaks with the system.
    view: Id = null,
    /// What the app said last. Null when nobody writes.
    told: ?Writing = null,
    /// What the system is composing. Its bytes are here. In a private text the app is not told.
    marked: Composed = .{},
    marked_bytes: [Composed.size_max]u8 = undefined,
    /// While the system reads a key.
    key: ?Reading = null,

    const Reading = struct {
        /// What the key writes without anybody in between.
        text: []const u8,
        was_composing: bool,
        meaning: Meaning = .nothing,
        is_command: bool = false,
    };

    const Meaning = enum { nothing, same, other };

    /// What is left of a key for the app.
    pub const Rest = enum {
        /// All of it, as if there were no input method.
        whole,
        /// Something else was written, and the key still does what it does.
        without_text,
        none,
    };

    fn context(method: *const InputMethod) Id {
        return send(Id, method.view, "inputContext", .{});
    }

    /// Another window has the keyboard.
    pub fn enter(method: *InputMethod, view: Id) void {
        if (method.view == view) return;
        method.leave(method.view);
        method.view = view;
    }

    /// The window lost the keyboard, or goes away. What was being composed is not written.
    pub fn leave(method: *InputMethod, view: Id) void {
        if (method.view != view) return;
        method.end();
        // What the app says next is said again to the context of whoever comes.
        method.tell(null);
        method.view = null;
    }

    /// Says only what changed.
    pub fn tell(method: *InputMethod, writing: ?Writing) void {
        if (std.meta.eql(method.told, writing)) return;
        const before = method.told;
        const is_same = before != null and writing != null and
            before.?.session == writing.?.session;
        // The app forgot it already.
        if (!is_same) method.forget();
        method.told = writing;
        const was_private = if (before) |some| some.is_private else false;
        const is_private = if (writing) |now| now.is_private else false;
        if (is_private != was_private) method.limit_sources(is_private);
        if (writing == null) return;
        // The words to choose from follow the caret.
        send(void, method.context(), "invalidateCharacterCoordinates", .{});
    }

    /// The words to choose from would show what is private. So only what needs none is allowed, as
    /// in the private fields of the system.
    fn limit_sources(method: *InputMethod, is_private: bool) void {
        const list = if (is_private) send(Id, objc.class("NSArray"), "arrayWithObject:", .{
            NSAllRomanInputSourcesLocaleIdentifier,
        }) else null;
        send(void, method.context(), "setAllowedInputSourceLocales:", .{list});
    }

    /// Commands are of the app, unless something is being composed: then control may choose words.
    pub fn wants(method: *const InputMethod, held: stdx.Modifiers) bool {
        if (method.told == null or held.super) return false;
        return !held.ctrl or method.is_composing();
    }

    pub fn is_composing(method: *const InputMethod) bool {
        return method.marked.text.len > 0;
    }

    /// `text` has to stay until `end_key`.
    pub fn start_key(method: *InputMethod, text: []const u8) void {
        assert(method.key == null);
        method.key = .{ .text = text, .was_composing = method.is_composing() };
    }

    pub fn end_key(method: *InputMethod, is_taken: bool) Rest {
        const key = method.key.?;
        method.key = null;
        return switch (key.meaning) {
            .same => .whole,
            .other => if (key.is_command) .without_text else .none,
            // Taken without a word: it chose among the words, for example.
            .nothing => if (is_taken and !key.is_command) .none else .whole,
        };
    }

    /// Lets the system read a key.
    pub fn read_key(method: *InputMethod, event: Id, text: []const u8) Rest {
        method.start_key(text);
        const is_taken = send(objc.Bool, method.context(), "handleEvent:", .{event});
        return method.end_key(objc.is_yes(is_taken));
    }

    /// What is being composed goes away, also in the app.
    pub fn end(method: *InputMethod) void {
        if (!method.is_composing()) return;
        method.forget();
        method.push_composed();
    }

    fn forget(method: *InputMethod) void {
        if (!method.is_composing()) return;
        method.marked = .{};
        send(void, method.context(), "discardMarkedText", .{});
    }

    fn compose(method: *InputMethod, text: []const u8, selected: Range) void {
        if (method.told == null) return;
        if (method.says_nothing(text)) return;
        method.note(.other);
        const start = byte_at(text, selected.location);
        const finish = byte_at(text, selected.location +| selected.length);
        const composed: Composed = .of(text, start, finish);
        const size = composed.text.len;
        @memcpy(method.marked_bytes[0..size], composed.text);
        method.marked = .{ .text = method.marked_bytes[0..size], .caret = composed.caret };
        method.push_composed();
    }

    fn write(method: *InputMethod, text: []const u8) void {
        if (method.told == null) return;
        if (method.key) |*key| {
            const is_first = key.meaning == .nothing and !key.was_composing;
            // Then it is a key like any other, which may be a shortcut too.
            if (is_first and text.len > 0 and std.mem.eql(u8, key.text, text)) {
                key.meaning = .same;
                return;
            }
        }
        if (method.says_nothing(text)) return;
        method.note(.other);
        const is_too_long = text.len > written_max;
        // Half of a text looks right and is not. It may be a secret, so the message says nothing
        // of it.
        if (is_too_long) {
            stdx.log.warn("an input method wrote too much, and it is left out", .{});
        }
        if (!is_too_long) method.push_written(text);
        if (!method.is_composing()) return;
        method.marked = .{};
        method.push_composed();
    }

    /// What is composed stays as it is, written.
    fn accept(method: *InputMethod) void {
        if (!method.is_composing()) return;
        var bytes: [Composed.size_max]u8 = undefined;
        const size = method.marked.text.len;
        @memcpy(bytes[0..size], method.marked.text);
        method.write(bytes[0..size]);
    }

    /// It leaves all clean where nothing was, and the key is still like any other.
    fn says_nothing(method: *const InputMethod, text: []const u8) bool {
        return text.len == 0 and !method.is_composing();
    }

    fn note(method: *InputMethod, meaning: Meaning) void {
        const key = if (method.key) |*key| key else return;
        const was_left_for_key = key.meaning == .same and meaning == .other;
        key.meaning = meaning;
        // The key says more than its own text, which does not arrive with it any more.
        if (was_left_for_key) method.push_written(key.text);
    }

    fn push_written(method: *InputMethod, text: []const u8) void {
        var pieces: KeyText.Pieces = .{ .rest = text };
        while (pieces.next()) |piece| method.push(.{ .input = .{ .text_written = piece } });
    }

    fn push_composed(method: *InputMethod) void {
        const writing = method.told orelse return;
        // Not even how many letters it has.
        if (writing.is_private) return;
        method.push(.{ .composed = method.marked });
    }

    fn push(method: *InputMethod, event: Event) void {
        method.queue.push(now_ns(), event);
        // The panel of emoji, the dictation and the list of words write without an event of
        // AppKit, and only an event ends the wait.
        const window: *MacWindow = @alignCast(@fieldParentPtr("input_method", method));
        if (!window.is_sending) window.wake();
    }

    fn marked_range(method: *const InputMethod) Range {
        if (!method.is_composing()) return .none;
        return .{ .location = 0, .length = units_of(method.marked.text) };
    }

    /// Of what is written around it nobody tells the system, so without anything composed the
    /// caret is always at the start of nothing.
    fn selected_range(method: *const InputMethod) Range {
        const text = method.marked.text;
        const caret = method.marked.caret orelse return .{ .location = 0, .length = 0 };
        const start = units_of(text[0..caret.start]);
        return .{ .location = start, .length = units_of(text[0..caret.end]) - start };
    }

    /// On the screen, where AppKit counts from the bottom. A popup may be elsewhere than where the
    /// window has it.
    fn place(method: *const InputMethod, popups: *const MacPopups) objc.Rect {
        const nowhere: objc.Rect = .{
            .origin = .{ .x = 0, .y = 0 },
            .size = .{ .width = 0, .height = 0 },
        };
        const writing = method.told orelse return nowhere;
        const inside: objc.Rect = .{
            .origin = .{ .x = @floatFromInt(writing.place.x), .y = @floatFromInt(writing.place.y) },
            .size = .{
                .width = @floatFromInt(writing.place.width),
                .height = @floatFromInt(writing.place.height),
            },
        };
        if (popups.seen_in_any(inside)) |seen| return seen;
        const window = send(Id, method.view, "window", .{});
        const in_window = send(objc.Rect, method.view, "convertRect:toView:", .{
            inside, @as(Id, null),
        });
        return send(objc.Rect, window, "convertRectToScreen:", .{in_window});
    }
};

fn byte_at(text: []const u8, units: u64) i32 {
    // What does not fit in a composed text is cut anyway.
    return @intCast(@min(stdx.byte_at_unit(text, units), Composed.size_max));
}

// What follows is what a view answers to `NSTextInputClient`.

const range_type = "{_NSRange=QQ}";
const rect_type = "{CGRect={CGPoint=dd}{CGSize=dd}}";

pub fn MethodsOf(
    comptime method_of: fn (Id) ?*InputMethod,
    comptime popups_of: fn (Id) ?*const MacPopups,
) type {
    return struct {
        pub const list = [_]objc.Added{
            .{
                .name = "insertText:replacementRange:",
                .types = "v@:@" ++ range_type,
                .function = @ptrCast(&insert_text),
            },
            .{
                .name = "setMarkedText:selectedRange:replacementRange:",
                .types = "v@:@" ++ range_type ++ range_type,
                .function = @ptrCast(&set_marked),
            },
            .{ .name = "unmarkText", .types = "v@:", .function = @ptrCast(&unmark) },
            .{ .name = "hasMarkedText", .types = "B@:", .function = @ptrCast(&has_marked) },
            .{ .name = "markedRange", .types = range_type ++ "@:", .function = @ptrCast(&marked) },
            .{
                .name = "selectedRange",
                .types = range_type ++ "@:",
                .function = @ptrCast(&selected),
            },
            .{ .name = "doCommandBySelector:", .types = "v@::", .function = @ptrCast(&command) },
            .{
                .name = "attributedSubstringForProposedRange:actualRange:",
                .types = "@@:" ++ range_type ++ "^" ++ range_type,
                .function = @ptrCast(&text_in),
            },
            .{
                .name = "validAttributesForMarkedText",
                .types = "@@:",
                .function = @ptrCast(&attributes),
            },
            .{
                .name = "firstRectForCharacterRange:actualRange:",
                .types = rect_type ++ "@:" ++ range_type ++ "^" ++ range_type,
                .function = @ptrCast(&place_of),
            },
            .{
                .name = "characterIndexForPoint:",
                .types = "Q@:{CGPoint=dd}",
                .function = @ptrCast(&index_at),
            },
        };

        /// The range to replace is only about what is being composed, which goes away anyway: the
        /// system does not know what else is written.
        fn insert_text(view: Id, _: Selector, text: Id, _: Range) callconv(.c) void {
            if (method_of(view)) |method| method.write(letters_of(text));
        }

        fn set_marked(view: Id, _: Selector, text: Id, chosen: Range, _: Range) callconv(.c) void {
            if (method_of(view)) |method| method.compose(letters_of(text), chosen);
        }

        fn unmark(view: Id, _: Selector) callconv(.c) void {
            if (method_of(view)) |method| method.accept();
        }

        fn has_marked(view: Id, _: Selector) callconv(.c) objc.Bool {
            const method = method_of(view) orelse return objc.bool_of(false);
            return objc.bool_of(method.is_composing());
        }

        fn marked(view: Id, _: Selector) callconv(.c) Range {
            const method = method_of(view) orelse return .none;
            return method.marked_range();
        }

        fn selected(view: Id, _: Selector) callconv(.c) Range {
            const method = method_of(view) orelse return .none;
            return method.selected_range();
        }

        /// What the key does is in the tables of gpuzi, so its name here does not matter.
        fn command(view: Id, _: Selector, _: Selector) callconv(.c) void {
            const method = method_of(view) orelse return;
            if (method.key) |*key| key.is_command = true;
        }

        fn text_in(_: Id, _: Selector, _: Range, _: ?*Range) callconv(.c) Id {
            return null;
        }

        /// All that is composed looks the same.
        fn attributes(_: Id, _: Selector) callconv(.c) Id {
            return send(Id, objc.class("NSArray"), "array", .{});
        }

        fn place_of(view: Id, _: Selector, _: Range, _: ?*Range) callconv(.c) objc.Rect {
            const method = method_of(view) orelse return std.mem.zeroes(objc.Rect);
            return method.place(popups_of(view).?);
        }

        fn index_at(_: Id, _: Selector, _: objc.Point) callconv(.c) u64 {
            return not_found;
        }
    };
}

/// It may come with attributes, or without them.
fn letters_of(text: Id) []const u8 {
    const kind = objc.class("NSAttributedString");
    const is_dressed = objc.is_yes(send(objc.Bool, text, "isKindOfClass:", .{kind}));
    return objc.bytes_of(if (is_dressed) send(Id, text, "string", .{}) else text);
}
