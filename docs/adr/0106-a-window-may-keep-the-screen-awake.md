# ADR 0106: a window may keep the screen awake

Status: accepted, 2026-12-24. Evidence: what Hyprland says of the window while it is asked (`inhibitingIdle`),
by hand, and a test in `src/platform/macos/surface.zig`.
Closes: nothing.

## Decision

1. **`context.ask_window(.{ .stay_awake = true })`** keeps the screen from going dark because nobody touches
   anything, and `false` lets it go again. Saying the same twice changes nothing.
2. **On Wayland it is `zwp_idle_inhibit_manager_v1`,** for the surface of that window. The compositor only
   listens while the window is seen.
3. **On a Mac it is an activity of `NSProcessInfo`** that keeps the screen and the computer awake. The system
   knows of apps and not of windows, so a window that is hidden counts too.
4. **It ends with the window,** and with the app.

## Why

A video, a presentation or a dashboard on a wall is looked at without touching it. GPUI has
`prevent_idle_system_sleep` for the computer. The screen is what the person misses first.

## Consequences

- A desktop without the protocol does nothing, as with the other things that are asked of a window.
- It is not checked by the simulator: nothing of the app depends on what the desktop did.
