# ADR 0046: the app controls its windows, and draws the title bar that the desktop does not

Status: accepted, 2026-12-21. Evidence: the checks of U14.
Closes: nothing.

## Decision

1. **How the desktop shows a window arrives with its size**, in `Geometry.state`: maximized, full screen,
   and who draws the title bar. Wayland says both at once, so a frame is never drawn with a new size and
   an old state. It is no new event, and the queue keeps its rules.
2. **A view reads it with `Context.window_state`**, and only the views that read it are described again
   when it changes.
3. **The app asks with `Context.ask_window`**: title, smallest size, minimize, maximize, full screen and
   close. Without a number it is the window whose input is being answered. The desktop may not do it, so
   nothing is assumed: what it did arrives as the state.
4. **`Keys.moves_window` makes an element the handle of the window**: pulling it moves the window, a double
   press maximizes it, and the right button opens the menu of the desktop. What is clicked, written in or
   dragged inside of it goes first.
5. **Pulling waits until the pointer moves 4 units.** From then on the desktop has the pointer, and asking at
   the press would take the second one of a double press.
6. **Where nobody else draws the edges, `Ui` pulls them**, 5 units inside the window and 14 along each corner,
   with their pointer. An app does nothing for it.
7. **The desktop is asked to draw the title bar**, with `xdg-decoration`, unless the app says
   `.title_bar = .app`: then nothing is asked, because Hyprland answers that it draws the bar also to who
   asks for its own. Without that protocol, as in GNOME, it is of the app.
8. **`TitleBar` describes nothing where the desktop has one.** An app has it always, and it is seen only when
   it is needed.
9. **A window whose four edges are against something has no edges to pull.** Hyprland says that of all its
   windows, and that they are maximized. There a window is maximized only if the app asked for it, or its
   button could never do it. `xdg_wm_base` is used in its second version, which says it, where there is one.
10. **The recordings are version 5**, because the size has a state.

## Why

- GTK always draws its own bar, and SDL uses a library that draws one for the app. The first ignores the
  desktops that have one, and the second is another dependency, with a look that is not the one of the app.
- An element that is the handle, instead of a function that the app calls on a press, cannot be called too
  late: the desktop only accepts it for the last press.

## Consequences

- In Hyprland, a window that the user maximizes with a key of the desktop is not known to be so.
- With its own edges, the 5 units next to them are not of the app: a bar that scrolls loses a part there.
- There is no shadow around the window of the app. It needs a surface larger than the window, and nobody
  has asked for it.
- The buttons of `TitleBar` do not take the focus. The desktop has keys for all that they do.
- `Store.moving_count` is now `Store.moving.count`.
