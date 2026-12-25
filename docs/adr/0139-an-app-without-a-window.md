# ADR 0139: an app without a window

Status: accepted, 2026-12-25. Evidence: the tests `everywhere` of `runtime`, `tray item`, `shortcut portal`,
`tray` and `global shortcuts` of `platform`, the windows that hide in `faults` and `x11`, and
`examples/guide/tray.zig`, which was seen in labwc with the tray of Waybar, on Wayland and on X11.

Closes: nothing.

## Decision

1. **An app goes on without a window by hiding it.** `Context.hide_window` takes it off the screen and
   `Context.raise_window` brings it back. To close the first window ends the app, as before.
2. **One icon in the tray, and all the shortcuts at once.** To change something, the app says all of it again:
   `show_tray` and `ask_global_shortcuts`, with one handler each. Their room is of the start, and none by default.
3. **The answer comes later, also on a Mac**, where it is known at once: `shown` and `missing` for the tray,
   `ready`, `refused` and `missing` for each shortcut. It may change while the app runs.
4. **Who showed the tray hears what is chosen in it.** There may be no window whose view could answer. For the same
   reason an entry is gray only when it says so, with `is_disabled`.
5. **On Linux the icon is a `StatusNotifierItem`** with the menu of `com.canonical.dbusmenu`, on the connection
   that the app has with the bus. Its name there goes away with the icon.
6. **On Linux the shortcuts are of the portal `GlobalShortcuts`.** A session binds one list, once, so another list
   is another session.
7. **On Wayland a hidden window gives up its role.** Its surface stays, with the swapchain, and what it was told is
   kept to say it again: the title, the limits, the icon, the parent and how it filled the screen. On X11 it is
   withdrawn.
8. **`Context.is_quit_asked`** tells the end of the app from the end of a window. On Linux nobody says it yet.

## Why

- Linux has all the cases: the bar may start later, and the person says the keys another day. An interface made for
  a Mac would have had an error where Linux has an answer.
- To go on after closing the first window would change the loop, the targets and `run`. To hide it keeps what the
  person was doing, and is what the apps of a tray do.
- The portal takes a whole list and the menu is read whole, so there is nothing to keep in step.
- To minimize is not to hide: Hyprland and the compositors of wlroots do nothing with it, and the others leave the
  window in their lists. A surface without a role is off the screen in all of them.
- The numbers of the entries say of which menu they are. A click that was on its way when the menu changed is of
  nobody, and not of the entry that came to its place.
- A shortcut is known by its name in the enum, because the portal keeps the choice of the person under it.

## Consequences

- A hidden window keeps its memory, and is not drawn. What changed is drawn when it comes back.
- The desktop places it as a new window, so it may come back in another place.
- The menu is copied whole each time that it is shown again, up to its room.
- GNOME shows no icons without an extension: there the app hears `missing`, and must not hide its window.
- The recordings have the news of both, so their format has another version.
