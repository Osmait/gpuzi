# ADR 0110: what the computer says of itself

Status: accepted, 2026-12-24. Evidence: `portals.dialogs`, where an invented desktop says all of it over a
real socket; the tests of `src/platform/power.zig`, `src/platform/surroundings.zig`, `src/stdx/desktop.zig`,
`src/runtime/surroundings_test.zig` and `src/runtime/title_bar_test.zig`.
Closes: nothing.

## Decision

1. **A view reads all of it through its context**, and is described again when it changes: `text_scale`,
   `title_buttons`, `saves_power`, `heat`, `keyboard_layout` and `display`.
2. **`Ui.hear_sleep`** tells an app that the computer goes to sleep, and that it woke up. Both are told, in
   that order, also when they arrive together.
3. **What costs one more connection is asked for.** The sleep and the energy are on the bus of the system on
   Linux, so `Sources.DesktopOptions.hears_power` is false until the app wants them.
4. **`WindowState.is_hidden` and `display`** come with the state of the window that was there already.
5. **`WindowCommand.ring_bell`** makes the sound of the desktop.
6. **`TitleBar.data.buttons`** may be `of_desktop`, and then its buttons are the ones that the person chose, at
   the side that they chose. By itself it has the three at the right, as before.

## Why

- GPUI has the same list. Of what it only has on paper on Linux, such as how hot the computer is, nothing is
  invented here either: `heat` is `usual` there, and the guide says so.
- **The screens keep their number.** Wayland tells of one screen at a time, and a list that moves when one is
  unplugged would make an app look at another screen without knowing it.
- **They travel as news of the desktop**, one at a time, so the queue needs no room for them, and a recording
  has them without a new kind of event.
- **Only who has the name on the bus is heard.** Any program may send a signal straight to the app, and one
  that says that the computer sleeps could make it save or let go of something.

## Consequences

- An app without `sources.desktop` hears none of this, and reads the usual values.
- A desktop without `org.gnome.desktop.interface` in its portal says no size of the texts, and it stays 1.
- The computer does not wait for the app before it sleeps. `logind` allows to ask for that, and nobody did yet.
- `is_hidden` needs version 6 of `xdg_wm_base`. A desktop that is older never says it.
- An app cannot choose the screen of a normal window. Wayland leaves that to the desktop.
