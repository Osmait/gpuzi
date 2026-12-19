# trazo

A native UI framework for Linux, written in Zig and drawn with Vulkan. State lives in entities
outside the tree, views are described in code, and the tree is retained: the work of a frame depends
on what changed, not on the size of the window.

**Status: phase 1.** There is no framework yet. This repository holds the plan, the base layer and
the harness that verifies both. The name is provisional and no license has been chosen.

```sh
zig build ci      # every check; the same command that CI runs
zig build gate    # what is missing to close the current phase
```

It needs Linux and Zig 0.17.1, and nothing else.

| Read | To learn |
| --- | --- |
| [PLAN.md](PLAN.md) | What gets built, in which order, and when a phase is done |
| [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md) | The layers and what each may use |
| [docs/STYLE.md](docs/STYLE.md) | How the code is written |
| [docs/TESTING.md](docs/TESTING.md) | How every rule of the plan is verified |
| [docs/phases](docs/phases) | A page for each finished phase, with examples to play with |
| [docs/adr](docs/adr) | Decisions, with their evidence |
| [AGENTS.md](AGENTS.md) | The steps of a change, for people and for coding agents |
