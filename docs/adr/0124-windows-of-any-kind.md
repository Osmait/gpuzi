# ADR 0124: up to sixteen windows, of any kind

Status: accepted, 2026-12-24. Evidence: the tests of `faults` about panels and sizes, and the test of `runtime`
that opens sixteen windows.

Closes: nothing.

It replaces the limit of four windows of
[ADR 0041](0041-several-windows-share-one-connection-and-one-store.md).

## Decision

1. **An app may have up to 16 windows.** `Ui.Options.windows` still says how many, and only those are reserved.
2. **Any window may be a part of the desktop**, with `linux.layer` in `context.open_window`, and not only the
   first one.
3. **A layer changes while it is open**, with `.layer` in `context.ask_window`: its edge, size, margins, depth,
   keyboard and what it reserves. The screen cannot change, because the protocol fixes it when it opens.
4. **An app changes the size of a window**, with `.size`. Nothing happens while it is maximized, in full screen
   or beside another one, where the desktop decides. The size is kept for when the window goes back from being
   maximized or in full screen (#483). On a Mac a maximized window is only a large one, and takes it at once.
5. **A window may let the pointer through**, with `takes_input = false` or with `.takes_input` later.
6. **Every window has popups**, up to the same number, and they close with it. ADR 0041 gave them only to
   the first one. The menus and the notices of each bar are popups of its own window, on every platform
   (#238).

## Why

- A bar for each screen, with its menus and notices, is one app. With four windows it had to be several.
- Sixteen is what fits in a set of 16 bits, and more than the screens and panels that a desktop has.
- What a window needs is large, so an app with one must not pay for the others: the lists of windows have as
  many places as the app asked for.
- An empty region is how Wayland says that the pointer goes to what is behind, and a Mac has the same.

## Consequences

- A `switch` over `WindowCommand` has three values more.
- `low.View.changed` returns 16 bits, one for each window.
- Hyprland says of all its windows that they are tiled. There the size is asked for with both limits of the window
  alike for one commit: it changes the ones that float and leaves the others. Seen in Hyprland 0.57.
- Hyprland takes no notice of the empty region of a window, only of the one of a panel. Seen there too.
- On a Mac `linux.layer` in a window gives `LayerShellMissing`, as in the first one, and `.layer` does nothing.
