//! What has to be known before something of the app runs: which window it is about, and whether the
//! app hears anything now. What a handler asks of its window goes to that one, and what it reads
//! of one is of that one.
//!
//! For `Ui` and the parts that it is made of.

const stdx = @import("stdx");
const Ui = @import("ui.zig").Ui;
const WindowIndex = stdx.WindowIndex;

/// Input, and what is described, is of this window from here on.
pub fn turn_to(ui: *Ui, window: WindowIndex) void {
    ui.at = window;
    ui.store.window_state = ui.window_here().now.state;
}

/// The one where the person writes, wherever the mouse is. The first one when it closed.
pub fn window_of_keys(ui: *const Ui) WindowIndex {
    return still_open(ui, ui.focus_window);
}

/// This one, or the first one when it closed since somebody meant it.
pub fn still_open(ui: *const Ui, window: WindowIndex) WindowIndex {
    return if (ui.windows[window.index()].now.is_shown) window else .main;
}

/// Somebody looks at another moment of the app, which does not hear anything meanwhile.
pub fn is_stopped(ui: *const Ui) bool {
    return if (ui.inspector) |inspector| inspector.is_in_the_past() else false;
}
