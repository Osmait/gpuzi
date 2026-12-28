//! The keys that write on a Mac. They are other ones than those of Linux, which are next to the
//! actions in `text_field.zig`, and `elements.zig` chooses. They come from the guide of Apple for
//! its users, and from the table of keys that AppKit itself reads.
//!
//! Nothing here calls the system, so both tables are tested in every one.

const std = @import("std");
const core = @import("core");
const AreaAction = @import("text_field.zig").AreaAction;
const TextAction = @import("text_field.zig").TextAction;

/// With command an arrow goes as far as it can, and with option by words. Control is what is left
/// of Emacs, which every text of a Mac has.
const field_shortcuts = core.shortcuts(TextAction, .{
    .{ "left", .left },
    .{ "right", .right },
    .{ "ctrl+b", .left },
    .{ "ctrl+f", .right },
    .{ "shift+left", .select_left },
    .{ "shift+right", .select_right },
    .{ "ctrl+shift+b", .select_left },
    .{ "ctrl+shift+f", .select_right },
    .{ "alt+left", .word_left },
    .{ "alt+right", .word_right },
    .{ "ctrl+alt+b", .word_left },
    .{ "ctrl+alt+f", .word_right },
    .{ "alt+shift+left", .select_word_left },
    .{ "alt+shift+right", .select_word_right },
    .{ "ctrl+alt+shift+b", .select_word_left },
    .{ "ctrl+alt+shift+f", .select_word_right },
    .{ "super+left", .row_start },
    .{ "super+right", .row_end },
    .{ "ctrl+left", .row_start },
    .{ "ctrl+right", .row_end },
    // These two know nothing of rows, and go over the whole line.
    .{ "ctrl+a", .start },
    .{ "ctrl+e", .end },
    .{ "super+shift+left", .select_row_start },
    .{ "super+shift+right", .select_row_end },
    .{ "ctrl+shift+left", .select_row_start },
    .{ "ctrl+shift+right", .select_row_end },
    .{ "ctrl+shift+a", .select_start },
    .{ "ctrl+shift+e", .select_end },
    // In an area `AreaAction` has them first. A field is a single line, so it is the same.
    .{ "super+up", .start },
    .{ "super+down", .end },
    .{ "super+shift+up", .select_start },
    .{ "super+shift+down", .select_end },
    // Apple only scrolls with these two, and an area cannot be asked for it. So they do what
    // whoever brings a keyboard from another system expects.
    .{ "home", .row_start },
    .{ "end", .row_end },
    .{ "shift+home", .select_row_start },
    .{ "shift+end", .select_row_end },
    .{ "super+a", .select_all },
    .{ "backspace", .delete_left },
    .{ "shift+backspace", .delete_left },
    .{ "ctrl+h", .delete_left },
    .{ "ctrl+backspace", .delete_left },
    .{ "delete", .delete_right },
    .{ "ctrl+d", .delete_right },
    .{ "alt+backspace", .delete_word_left },
    .{ "ctrl+alt+backspace", .delete_word_left },
    .{ "alt+delete", .delete_word_right },
    .{ "super+backspace", .delete_row_start },
    .{ "ctrl+k", .delete_end },
    .{ "super+c", .copy },
    .{ "super+x", .cut },
    .{ "super+v", .paste },
    .{ "super+z", .undo },
    .{ "super+shift+z", .redo },
    .{ "enter", .submit },
});

/// They go before those of a field, because some keys are in both.
const area_moves = core.shortcuts(AreaAction, .{
    .{ "super+up", .text_start },
    .{ "super+down", .text_end },
    .{ "super+shift+up", .select_text_start },
    .{ "super+shift+down", .select_text_end },
});

/// What a field answers, and what an area answers before it.
pub const text_shortcuts: []const core.Shortcut = area_moves ++ field_shortcuts;

/// Those of an area that are in no field. `enter` starts a line and `super+enter` submits.
pub const area_shortcuts = core.shortcuts(AreaAction, .{
    .{ "up", .up },
    .{ "down", .down },
    .{ "ctrl+p", .up },
    .{ "ctrl+n", .down },
    .{ "shift+up", .select_up },
    .{ "shift+down", .select_down },
    .{ "ctrl+shift+p", .select_up },
    .{ "ctrl+shift+n", .select_down },
    // As with home and end: Apple only scrolls with them.
    .{ "page_up", .page_up },
    .{ "page_down", .page_down },
    .{ "shift+page_up", .select_page_up },
    .{ "shift+page_down", .select_page_down },
    .{ "enter", .new_line },
    .{ "shift+enter", .new_line },
    .{ "alt+enter", .new_line },
    .{ "ctrl+enter", .new_line },
    .{ "super+enter", .submit },
});

test "mac keys: a key does one thing in a field, and one in an area" {
    for (text_shortcuts ++ area_shortcuts, 0..) |shortcut, index| {
        for ((text_shortcuts ++ area_shortcuts)[index + 1 ..]) |other| {
            if (!std.meta.eql(shortcut.stroke, other.stroke)) continue;
            // Whoever is asked first answers, and only an area knows its own actions.
            const is_of_area = shortcut.action.as(AreaAction) != null;
            const is_enter = shortcut.stroke.symbol == .enter;
            try std.testing.expect(is_of_area or is_enter);
            try std.testing.expect(shortcut.action.group != other.action.group);
        }
    }
}
