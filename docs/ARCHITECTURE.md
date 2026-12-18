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
| The others | Not started. Each has the phase in which it may start |

`layout`, `text`, `scene`, `core` and `elements` are deterministic: the same events give the same
result. Time, input, tasks and chance reach them only through the event queue.

## Starting a layer

1. Its phase has to be the current one.
2. Create `src/<layer>/<layer>.zig` and set `.implemented = true` in the table.
3. Add a system for it to the simulator, and faults that the system must notice.
