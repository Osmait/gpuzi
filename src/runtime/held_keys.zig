//! The keys that are held, and which element heard each of them go down (ADR 0116).
//!
//! That one hears the rest: a player that walks while a key is held would walk for ever if the
//! focus went somewhere else before the key went up, or the window lost it.

const core = @import("core");
const platform = @import("platform");
const stdx = @import("stdx");
const InputEvent = @import("loop.zig").InputEvent;
const Ui = @import("ui.zig").Ui;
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
            .focus_lost, .reset => keys.let_all_go(ui),
            else => {},
        }
    }

    /// Nobody will say when they go up.
    pub fn let_all_go(keys: *HeldKeys, ui: *Ui) void {
        for (&keys.entries) |*entry| {
            const held = entry.* orelse continue;
            entry.* = null;
            tell(ui, &held, .{}, .release);
        }
    }

    fn let_go(keys: *HeldKeys, ui: *Ui, place: u16, modifiers: stdx.Modifiers) void {
        const entry = keys.find(place) orelse return;
        tell(ui, &entry.*.?, modifiers, .release);
        entry.* = null;
    }

    fn find(keys: *HeldKeys, place: u16) ?*?Held {
        for (&keys.entries) |*entry| {
            if (entry.*) |held| if (held.place == place) return entry;
        }
        return null;
    }

    fn tell(
        ui: *Ui,
        held: *const Held,
        modifiers: stdx.Modifiers,
        what: core.Struck.What,
    ) void {
        // The key may have closed its window.
        const window = ui.frame_of(held.window);
        const handler = window.strike(held.id, .{
            .symbol = held.symbol,
            .place = held.place,
            .modifiers = modifiers,
            .what = what,
        }) orelse return;
        _ = ui.store.dispatch(handler);
    }

    /// The queue only lets through the numbers that a keyboard has.
    fn place_of(key: platform.Key) u16 {
        return @intCast(@backingInt(key));
    }
};
