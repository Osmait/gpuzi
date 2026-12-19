# ADR 0024: one surface, a window or a part of the desktop

Status: proposed, 2026-12-19. Evidence: `tests/faults`, with a compositor that has layers.
Closes: nothing.

## Decision

1. `App.Options.layer` chooses. Without it there is a window. With it the same surface is a layer of the
   desktop, from `wlr-layer-shell`. Only who says the size, who acknowledges it and how it closes are
   different. `Loop`, `Ui` and the GPU do not know which one it is.
2. The app says one edge, and a size where zero means from edge to edge. The anchors come from that, so the
   combinations that the protocol forbids cannot be written.
3. When the screen of a layer goes away, the surface is closed and `run` returns, as when a user closes a
   window. Whoever wrote the app decides whether to open it again. A bar does.
4. Without the protocol, `init` gives `LayerShellMissing`. With a screen that has no such name,
   `OutputMissing`. If the surface is closed before it has a size, `SurfaceClosed`.
5. It asks for version 4 of the protocol, the first one where a layer can have the keyboard on demand.
6. A size larger than any screen is cut before it is kept, because here it has no sign and may be anything.

## Why not something else

- A window type of its own: the same code for the scale, the frames and the pointer would be there twice.
- Moving the layer to another screen by itself: the app has nothing to say about where, and what was on the
  screen that is gone may not be wanted on the other one.
- Giving the anchors to the app: two of the sixteen are what a bar wants, and some close the connection.

## Consequences

- An app has one surface, as the plan says. A bar for two screens is two processes for now.
- A corner cannot be asked for yet. Notifications will need it.
- GNOME does not have this protocol, so a bar does not run there.
