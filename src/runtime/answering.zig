//! What has to be known before something of the app runs: which window it is about, and whether the
//! app hears anything now. What a handler asks of its window goes to that one, and what it reads
//! of one is of that one.
//!
//! For `Ui` and the parts that it is made of.

const core = @import("core");
const stdx = @import("stdx");
const Ui = @import("ui.zig").Ui;
const WindowIndex = stdx.WindowIndex;

/// Input, and what is described, is of this window from here on.
pub fn turn_to(ui: *Ui, window: WindowIndex) void {
    // What was asked until now of "the window" is of the one before, also when it is done later.
    for (ui.store.window_wishes[0..ui.store.window_wish_count]) |*wish| switch (wish.*) {
        .command => |*command| if (command.window == null) {
            command.window = ui.at;
        },
        // They say which one.
        .open, .close, .keep, .hide, .raise, .paint => {},
    };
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

/// Runs a handler that is about something in this window, which may have closed, while another one
/// may be answered. That one is answered again when it returns.
pub fn run_in(ui: *Ui, window: WindowIndex, handler: core.Handler, told: []const u8) void {
    const before = ui.at;
    if (window == before) {
        _ = ui.store.dispatch_told(handler, told);
        return;
    }
    const was_open = still_open(ui, before) == before;
    turn_to(ui, still_open(ui, window));
    _ = ui.store.dispatch_told(handler, told);
    // The handler may have closed it.
    turn_to(ui, if (was_open) still_open(ui, before) else before);
}

/// Somebody looks at another moment of the app, which does not hear anything meanwhile.
pub fn is_stopped(ui: *const Ui) bool {
    return if (ui.inspector) |inspector| inspector.is_in_the_past() else false;
}
