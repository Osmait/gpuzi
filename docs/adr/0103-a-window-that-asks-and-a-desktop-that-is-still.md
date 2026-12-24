# ADR 0103: a window that asks, and a desktop that is still

Status: accepted, 2026-12-24. Evidence: the tests of `runtime`, and `tests/portals`. Asking for attention
was seen by hand in a session of Hyprland, which said that the window is urgent.
Closes: nothing.

## Decision

The list of what GPUI offers was read beside `docs/api.txt`. Of what was missing, these four were added:

1. **`Ui.hear_close(window, handler)`** is told when the person asks to close a window, also the first one,
   and the window stays. The app closes it with `Context.close_window`, which now takes the first one too
   and ends the app. With no handler, or when whoever had it is gone, or while the inspector has the app
   stopped, it closes as before.
2. **`Context.reduces_motion()`** says whether the person asked for things that do not move. On Linux it is
   `reduced-motion` of the portal of settings, and on a Mac what `NSWorkspace` says. A view that reads it is
   described again when it changes, as with `color_scheme`.
3. **`WindowCommand.ask_attention`** marks a window that the person is not in. On Wayland it asks for a word
   of `xdg-activation` without a press, which a compositor does not believe for the focus and takes as
   urgent.
4. **`Paint.hovered_border`** is the border under the mouse, beside `hovered_fill` and `pressed_fill`.

## Why

- An app could not keep what was not saved: the first window closed and `run` ended, and nobody was asked.
- gpuzi does not stop animations by itself. They are of the app, which knows what it means to be at the end.
- The rest of the list was left out. Some of it is of one system only, such as the menu of the dock or
  native tabs. Some has another way here, such as groups that change together under the mouse, which
  `on_inside` does. And some has nobody who asked for it yet: secrets kept by the system, addresses that
  open the app, keeping the screen on, dots in the middle of a cut text, wavy lines, and letters painted
  with the three colors of each point.

## Consequences

- An app that hears `hear_close` and never closes can only be ended from outside.
- A recording may have one more kind of news. Its version stays, because the older ones are read as before.
- Portals from before `ReadOne` are not asked about motion, because none of them knows of it.
