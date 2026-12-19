# trazo

A native UI framework for Linux, written in Zig and drawn with Vulkan. State lives in entities
outside the tree, views are described in code, and the tree is retained: the work of a frame depends
on what changed, not on the size of the window.

**Status: phase 1.** It opens a window and draws rectangles, shadows and clips. There is no text, no
input and no layout yet. The name is provisional and no license has been chosen.

```sh
zig build ci      # every check; the same command that CI runs
zig build gate    # what is missing to close the current phase
zig build rectangles                       # open the example
zig build golden -- check tests/golden     # compare with the reference images
```

It needs Linux, Zig 0.17.1, `glslc`, and the development files of Vulkan, Wayland and
wayland-protocols. The example needs a Vulkan 1.3 driver. The images also need the Khronos validation
layer and a driver in software, such as lavapipe.

| Read | To learn |
| --- | --- |
| [PLAN.md](PLAN.md) | What gets built, in which order, and when a phase is done |
| [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md) | The layers and what each may use |
| [docs/STYLE.md](docs/STYLE.md) | How the code is written |
| [docs/TESTING.md](docs/TESTING.md) | How every rule of the plan is verified |
| [docs/phases](docs/phases) | A page for each finished phase, with examples to play with |
| [docs/adr](docs/adr) | Decisions, with their evidence |
| [AGENTS.md](AGENTS.md) | The steps of a change, for people and for coding agents |
