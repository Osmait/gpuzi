# Architecture

`PLAN.md` explains the design. This page describes what exists and how its limits are enforced.

## Layers

`plan/layers.zon` is the diagram of the plan as data. `build.zig` makes one module per layer and
gives it only the imports of the table, so a forbidden import does not compile.

```
app, examples
     │
  runtime      connects everything; the only one that sees platform and gpu
     │
  elements     div, text, image, list, text_input
     │
    core       entities, views, reconciliation, focus, events
  ┌──┼────┐
layout text scene
  └──┼────┘
    stdx       pools, allocator with phases, generator, assert

platform → wayland | headless        gpu → vulkan | recorder
```

| Layer | State |
| --- | --- |
| `stdx` | `assert`, `Pool`, `PhasedAllocator`, `Prng` |
| `layout` | `Engine`: flexbox that works out again only what a change reaches (ADR 0011) |
| `scene` | `Scene`: the list of shapes of a frame, in paint order (ADR 0004) |
| `core` | `Store` with the entities (ADR 0012), `Frame` with the tree and what is seen (ADR 0014) |
| `platform` | `EventQueue`, and the windows `WaylandWindow` and `HeadlessWindow` (ADR 0013) |
| `gpu` | `Window`, `Offscreen`, and `Recorder` for tests. Each has `Glyphs`, the atlases (ADR 0016) |
| `runtime` | `App`, `Loop`, and `Ui`, which joins a `Store` and a `Frame` |
| `text`, `elements` | Not started. Each has the phase in which it may start |

`layout`, `text`, `scene`, `core` and `elements` are deterministic: the same events give the same
result. Time, input, tasks and chance reach them only through the event queue.

## From a click to the screen

`Ui` in `src/runtime/ui.zig` joins the parts. `examples/lights.zig` is an app that uses it.

1. `WaylandWindow` writes what happened in the `EventQueue`. `Loop` takes at most 256 events per turn.
2. `Ui` looks up the place in the last frame that the compositor took, which is what the user sees, and
   finds a `Handler`. Letting the button go over the same handler is a click. Anything else cancels it.
3. `Store` runs that function of that entity. It changes entities and marks their views.
4. `Frame` describes only the marked views, compares them with the tree, and lays out and paints what
   changed. If something does not fit, the window stays as it was and the app is told.
5. The scene goes to the GPU. The frame starts to answer clicks when the compositor takes it. If it was
   lost, it is drawn again.

When nothing changed, the loop sleeps and draws nothing.

## Starting a layer

1. Its phase has to be the current one.
2. Create `src/<layer>/<layer>.zig` and set `.implemented = true` in the table.
3. Add a system for it to the simulator, and faults that the system must notice.
