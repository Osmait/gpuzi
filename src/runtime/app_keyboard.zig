//! What the keyboard holds, and what its keys do: a shortcut, which may have two keys, or writing.
//!
//! The window may lose the focus or close, something may be lost, the inspector may take the keys,
//! and another app may go on with the same `Ui`. Then nobody says that a key goes up, and all that
//! is held ends with one call: `let_go`.

const std = @import("std");
const core = @import("core");
const elements = @import("elements");
const platform = @import("platform");
const stdx = @import("stdx");
const answering = @import("answering.zig");
const HeldKeys = @import("held_keys.zig").HeldKeys;
const Ui = @import("ui.zig").Ui;
const Written = @import("written.zig").Written;
const WindowIndex = stdx.WindowIndex;

pub const AppKeyboard = struct {
    held_keys: HeldKeys = .{},
    /// What an input method is writing, until all of it came.
    written: Written = .{},
    modifiers_listener: ?core.HandlerOf(stdx.Modifiers) = null,
    /// What it heard last.
    modifiers_told: stdx.Modifiers = .{},
    /// The window with the focus closed, and who holds something has not heard of it yet.
    is_lost: bool = false,
    /// The second key of a shortcut, while it is held. It did what it had to do.
    spent: ?platform.Key = null,

    /// The first key of a shortcut of two, while the second one is waited for.
    pub const Chord = struct {
        press: platform.KeyPress,
        /// Where it was pressed.
        window: WindowIndex,
        /// Null for a key that does nothing alone, which waits for the next one.
        due_ns: ?u64,

        /// Long enough for whoever looks for the second key, and as other editors wait.
        const wait_ns = std.time.ns_per_s;
    };

    /// Nobody will say how any of it goes on. `modifiers` are the ones that are held all the same.
    ///
    /// Nothing is held any more when the first handler hears it, because it may do anything: close
    /// a window, open another one, or ask for more.
    pub fn let_go(keyboard: *AppKeyboard, ui: *Ui, modifiers: stdx.Modifiers) void {
        const chord = ui.chord;
        ui.chord = null;
        ui.is_pointer_hidden = false;
        keyboard.written.forget();
        keyboard.is_lost = false;
        keyboard.spent = null;
        keyboard.held_keys.let_all_go(ui);
        // The first key does nothing, but a letter that somebody wrote is still written.
        if (chord) |some| _ = write(ui, some.window, some.press.text.slice(), .key);
        keyboard.tell_modifiers(ui, modifiers);
    }

    /// The window with the focus closed. What it holds is let go when no handler runs.
    pub fn lose(keyboard: *AppKeyboard, ui: *const Ui) void {
        keyboard.is_lost = ui.chord != null or ui.is_pointer_hidden or keyboard.written.is_open or
            keyboard.modifiers_told != stdx.Modifiers{} or keyboard.held_keys.is_holding();
    }

    /// Only when they are others. A reset and the end of the focus change them too.
    pub fn tell_modifiers(keyboard: *AppKeyboard, ui: *Ui, held: stdx.Modifiers) void {
        const listener = keyboard.modifiers_listener orelse return;
        if (keyboard.modifiers_told == held) return;
        keyboard.modifiers_told = held;
        answering.run_in(ui, ui.focus_window, listener.with(held), "");
    }

    /// Of what an input method writes, which may come in several.
    pub fn write_piece(keyboard: *AppKeyboard, ui: *Ui, piece: *const platform.KeyText) void {
        // That letter was written before.
        end_chord(ui);
        const text = keyboard.written.add(piece) orelse return;
        _ = write(ui, ui.at, text, .input_method);
    }

    pub fn hide_pointer(ui: *Ui, input: platform.Input) void {
        switch (input) {
            .text_written => ui.is_pointer_hidden = ui.here().is_writing(),
            .key_pressed => |press| if (press.text.size > 0 and ui.here().is_writing()) {
                ui.is_pointer_hidden = true;
            },
            .pointer_moved, .pointer_entered, .pointer_left => ui.is_pointer_hidden = false,
            .button_pressed, .scrolled, .focus_lost, .reset => ui.is_pointer_hidden = false,
            else => {},
        }
    }

    /// Who reads `Context.first_key` is described again when another one waits, or none.
    pub fn tell_first_key(ui: *Ui) void {
        const now = if (ui.chord) |chord| chord.press.stroke else null;
        if (std.meta.eql(ui.store.first_key, now)) return;
        ui.store.first_key = now;
        ui.store.wake_desktop_readers();
    }

    /// The first key of a shortcut of two only waits. If the second one is none that goes with it,
    /// or takes too long, it does what it does alone (ADR 0109).
    pub fn press_in_chord(ui: *Ui, press: platform.KeyPress, time_ns: u64) void {
        // A modifier alone, which the second key may need.
        if (ui.keyboard.spent == press.key) ui.keyboard.spent = null;
        const stroke = press.stroke orelse {
            if (press.text.size > 0) {
                if (drop_after(ui, press.key)) return;
                end_chord(ui);
            }
            return press_key(ui, press, .first);
        };
        if (ui.chord) |chord| {
            if (try_shortcuts(ui, ui.store.shortcuts, chord.press.stroke.?, stroke)) {
                ui.chord = null;
                ui.keyboard.spent = press.key;
                return;
            }
            if (drop_after(ui, press.key)) return;
            end_chord(ui);
        }
        const starts = for (ui.store.shortcuts) |shortcut| {
            if (shortcut.then == null or !std.meta.eql(shortcut.stroke, stroke)) continue;
            if (ui.here().answer(shortcut.action) != null) break true;
        } else false;
        if (!starts) return press_key(ui, press, .first);
        ui.chord = .{
            .press = press,
            .window = ui.at,
            .due_ns = if (does_nothing(ui, stroke)) null else time_ns + Chord.wait_ns,
        };
    }

    /// What comes after a key that does nothing alone is said to the app, and is no letter of a
    /// text when it goes with none (ADR 0163).
    fn drop_after(ui: *Ui, key: platform.Key) bool {
        const chord = ui.chord orelse return false;
        if (chord.due_ns != null) return false;
        ui.chord = null;
        ui.keyboard.spent = key;
        return true;
    }

    /// The first key of a shortcut of two is held while the second one is looked for, and the
    /// second one after it ran.
    pub fn repeat_key(ui: *Ui, press: platform.KeyPress) void {
        if (ui.chord != null or ui.keyboard.spent == press.key) return;
        press_key(ui, press, .held);
    }

    pub fn end_chord(ui: *Ui) void {
        const chord = ui.chord orelse return;
        ui.chord = null;
        const before = ui.at;
        answering.turn_to(ui, chord.window);
        defer answering.turn_to(ui, before);
        press_key(ui, chord.press, .first);
    }

    /// Nobody waits for the second key any more, and the first one does nothing. But a letter that
    /// somebody wrote is still written.
    pub fn forget_chord(ui: *Ui) void {
        const chord = ui.chord orelse return;
        ui.chord = null;
        const is_written = write(ui, chord.window, chord.press.text.slice(), .key);
        // It is still held, and what it repeats does nothing either.
        if (!is_written) ui.keyboard.spent = chord.press.key;
    }

    /// Shortcuts go first, then what every window does, and what is left is writing (ADR 0020).
    pub fn press_key(ui: *Ui, press: platform.KeyPress, time: enum { first, held }) void {
        if (press.stroke) |stroke| {
            // The app may give other keys to the fields, or use theirs for something else.
            if (try_shortcuts(ui, ui.store.shortcuts, stroke, null)) return;
            // Or the person left it without anything to do, and then it only writes.
            if (does_nothing(ui, stroke)) {
                _ = write(ui, ui.at, press.text.slice(), .key);
                return;
            }
            const lists = [_][]const core.Shortcut{
                elements.menu_shortcuts,
                elements.text_shortcuts,
                elements.area_shortcuts,
                elements.control_shortcuts,
            };
            for (lists) |list| {
                if (try_shortcuts(ui, list, stroke, null)) return;
            }
            if (stroke.symbol == .tab) {
                const modifiers = stroke.modifiers;
                const is_back = std.meta.eql(modifiers, .{ .shift = true });
                if (is_back or std.meta.eql(modifiers, .{})) return move_focus(ui, is_back);
            }
        }
        if (write(ui, ui.at, press.text.slice(), .key)) return;
        // Holding it is one click, or what it runs would run again and again.
        if (time == .held) return;
        const stroke = press.stroke orelse return;
        // As a click on what has the focus. If it writes, these are letters like any other.
        const space: stdx.Symbol = .of(' ');
        const is_press = stroke.symbol == .enter or stroke.symbol == space;
        if (!is_press or !std.meta.eql(stroke.modifiers, .{})) return;
        if (ui.here().click_focus()) |handler| _ = ui.store.dispatch(handler);
    }

    fn does_nothing(ui: *const Ui, stroke: stdx.Stroke) bool {
        for (ui.store.shortcuts) |shortcut| {
            if (shortcut.then != null or !std.meta.eql(shortcut.stroke, stroke)) continue;
            if (std.meta.eql(shortcut.action, .nothing)) return true;
        }
        return false;
    }

    /// What an element floats closes when the focus leaves it.
    fn move_focus(ui: *Ui, is_back: bool) void {
        const frame = ui.here();
        // It may have opened after the last frame. A refused one is told, and the focus moves.
        if (frame.has_changed) _ = ui.lay_out(ui.at);
        const before = frame.focus.current;
        frame.move_focus(if (is_back) .backward else .forward);
        const left = frame.left_floats(before orelse return);
        for (left.handlers[0..left.count]) |handler| _ = ui.store.dispatch(handler);
    }

    /// False when nobody answers.
    fn try_shortcuts(
        ui: *Ui,
        list: []const core.Shortcut,
        stroke: stdx.Stroke,
        then: ?stdx.Stroke,
    ) bool {
        for (list) |shortcut| {
            if (!std.meta.eql(shortcut.stroke, stroke)) continue;
            if (!std.meta.eql(shortcut.then, then)) continue;
            const handler = ui.here().answer(shortcut.action) orelse continue;
            _ = ui.store.dispatch(handler);
            return true;
        }
        return false;
    }

    /// In the window where the keys were pressed. False when nobody writes there.
    fn write(
        ui: *Ui,
        window: WindowIndex,
        text: []const u8,
        by: enum { key, input_method },
    ) bool {
        const frame = ui.frame_of(window);
        if (text.len > 0 and frame.takes_whole()) {
            const typed: core.Typed = switch (by) {
                .key => .of(text[0..core.Typed.fitting(text)]),
                .input_method => .by_input_method,
            };
            answering.run_in(ui, window, frame.write(typed) orelse return false, text);
            return true;
        }
        var rest = text;
        while (rest.len > 0) {
            const size = core.Typed.fitting(rest);
            const handler = frame.write(.of(rest[0..size])) orelse return false;
            answering.run_in(ui, window, handler, "");
            rest = rest[size..];
        }
        return text.len > 0;
    }
};
