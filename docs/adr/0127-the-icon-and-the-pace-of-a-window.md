# ADR 0127: a window has an icon of its own, and may be drawn less often

Status: accepted, 2026-12-24. Evidence: the tests of `faults` about icons, the ones of the loop about the pace,
and `platform`.

Closes: nothing.

## Decision

1. **`.icon` in `context.ask_window`** gives a window the icon of a name of the theme, or some pixels, or the
   one of the app again. On Linux it goes through `xdg-toplevel-icon`, where the desktop has it. On a Mac,
   pixels are what the Dock shows while the window is minimized, because a window has no other icon there.
2. **The pixels are RGBA in a square of up to 512**, as in the other images that an app gives. What is wrong is
   said in the log, and the window stays as it was.
3. **`App.Options.pace` says how long there is at least from one frame to the next one**, apart for a window
   without the focus, for a computer that saves energy and for one that is hot. The longest one counts.
4. **Only what nobody waits for is delayed**: what moves, a timer, a message. What a person does, pastes or
   drops is drawn at once, and so is a new size.
5. **The app asks for it.** Without `pace` nothing changes.

## Why

- A chat with a picture for each person, or an editor with several projects, is easier to find in a list of
  windows with an icon for each one.
- An animation in a window that is only half seen costs as much as in the one that is used.
- GPUI does it for all apps from the start. A video in a second screen would then go at half its speed, and
  whoever wrote it would not know why.
- The loop waits until the time comes, and does not wake up before it.

## Consequences

- A `switch` over `WindowCommand` has one value more.
- `saving_ns` and `hot_ns` need `hears_power`, which on Linux is one more connection. Without it, the log says
  so.
- Hyprland has no icons for windows, so there `.icon` does nothing. Only Linux and the Mac were written.
