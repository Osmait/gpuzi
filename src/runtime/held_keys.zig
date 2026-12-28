//! The keys that are held, and which element heard each of them go down (ADR 0116).
//!
//! That one hears the rest: a player that walks while a key is held would walk for ever if the
//! focus went somewhere else before the key went up, or the window lost it.

const core = @import("core");
const platform = @import("platform");
const stdx = @import("stdx");
const InputEvent = @import("loop.zig").InputEvent;
const Ui = @import("ui.zig").Ui;
const answering = @import("answering.zig");
const WindowIndex = stdx.WindowIndex;

pub const HeldKeys = struct {
    entries: [held_max]?Held = @splat(null),

    /// Nobody has more fingers. One more key is not heard at all, instead of half of it.
    const held_max = 16;

    const Held = struct {
        place: u16,
        symbol: stdx.Symbol,
        id: core.ElementId,
        window: WindowIndex,
        /// What it was told last. Its element may go away before the key goes up.
        heard: ?core.Heard(core.Struck) = null,
    };

    pub fn hear(keys: *HeldKeys, ui: *Ui, event: InputEvent) void {
        const modifiers = event.state.modifiers;
        switch (event.input) {
            .key_pressed => |press| {
                const place = place_of(press.key);
                // Its release may have been lost.
                keys.let_go(ui, place, modifiers);
                const id = ui.here().struck_at() orelse return;
                const free = for (&keys.entries) |*entry| {
                    if (entry.* == null) break entry;
                } else return;
                free.* = .{
                    .place = place,
                    .symbol = if (press.stroke) |stroke| stroke.symbol else @fromBackingInt(0),
                    .id = id,
                    .window = ui.at,
                };
                tell(ui, &free.*.?, modifiers, .press);
            },
            // Without a stroke it is the rest of a long text.
            .key_repeated => |press| if (press.stroke != null) {
                const entry = keys.find(place_of(press.key)) orelse return;
                tell(ui, &entry.*.?, modifiers, .repeat);
            },
            .key_released => |key| keys.let_go(ui, place_of(key), modifiers),
            else => {},
        }
    }

    /// Nobody will say when they go up. None is held any more when the first one is told.
    pub fn let_all_go(keys: *HeldKeys, ui: *Ui) void {
        var entries = keys.entries;
        keys.entries = @splat(null);
        for (&entries) |*entry| if (entry.*) |*held| tell(ui, held, .{}, .release);
    }

    pub fn is_holding(keys: *const HeldKeys) bool {
        for (&keys.entries) |*entry| if (entry.* != null) return true;
        return false;
    }

    fn let_go(keys: *HeldKeys, ui: *Ui, place: u16, modifiers: stdx.Modifiers) void {
        const entry = keys.find(place) orelse return;
        var held = entry.*.?;
        entry.* = null;
        tell(ui, &held, modifiers, .release);
    }

    fn find(keys: *HeldKeys, place: u16) ?*?Held {
        for (&keys.entries) |*entry| {
            if (entry.*) |held| if (held.place == place) return entry;
        }
        return null;
    }

    fn tell(
        ui: *Ui,
        held: *Held,
        modifiers: stdx.Modifiers,
        what: core.Struck.What,
    ) void {
        const struck: core.Struck = .{
            .symbol = held.symbol,
            .place = held.place,
            .modifiers = modifiers,
            .what = what,
        };
        // What a window that closed had is still in its frame.
        const heard = ui.frame_of(held.window).strike(held.id, struck) orelse gone: {
            if (what != .release) return;
            var last = held.heard orelse return;
            last.given = struck;
            break :gone last;
        };
        held.heard = heard;
        answering.run_in(ui, held.window, heard.ready(), "");
    }

    /// The queue only lets through the numbers that a keyboard has.
    fn place_of(key: platform.Key) u16 {
        return @intCast(@backingInt(key));
    }
};
