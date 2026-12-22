# gpuzi

A native UI framework for Linux, written in Zig and drawn with Vulkan. State lives in entities
outside the tree, views are described in code, and the tree is retained: the work of a frame depends
on what changed, not on the size of the window.

**Status: phase 4.** It opens a window, places boxes with the rules of flexbox, keeps the state of the
app in entities, answers to the mouse and the keyboard, and writes text in any direction. It
has text fields with undo and with input methods for Chinese, Japanese and Korean, shortcuts, copy and
paste, long lists that scroll, timers and bars for the desktop. What somebody did can be recorded and
done again without a screen.

```sh
zig build ci      # every check; the same command that CI runs
zig build gate    # what is missing to close the current phase
zig build counter                          # open examples/counter.zig, the smallest app with text
zig build lights                           # open the game of examples/lights.zig
zig build search                           # open the search tool of examples/search.zig, for the keyboard
zig build notes                            # open the editor of notes of examples/notes.zig
zig build chat                             # open the chat of examples/chat.zig, with photos and a chart
zig build bar                              # open the bar for Hyprland of examples/bar.zig
zig build measure-rows                     # time a list of 3,000 rows
zig build measure-text                     # time a window full of text
zig build measure-typing                   # time the answer to a key and to the wheel
zig build measure-frames -- scroll          # time whole frames on the screen; also cursor and row
zig build golden -- check tests/golden     # compare with the reference images
```

It needs Linux, Zig 0.17.1, `glslc`, and the development files of Vulkan, Wayland,
wayland-protocols, xkbcommon, HarfBuzz, FreeType and Fontconfig. The examples need a Vulkan 1.3
driver. The images also need the Khronos validation layer and a driver in software, such as lavapipe.

| Read | To learn |
| --- | --- |
| [docs/guide](docs/guide/README.md) | How to make an app with gpuzi, from an empty folder |
| [PLAN.md](PLAN.md) | What gets built, in which order, and when a phase is done |
| [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md) | The layers and what each may use |
| [docs/STYLE.md](docs/STYLE.md) | How the code is written |
| [docs/TESTING.md](docs/TESTING.md) | How every rule of the plan is verified |
| [docs/BENCHMARKS.md](docs/BENCHMARKS.md) | How gpuzi compares with other frameworks, and who wrote each app |
| [docs/phases](docs/phases) | A page for each finished phase, with examples to play with |
| [docs/adr](docs/adr) | Decisions, with their evidence |
| [AGENTS.md](AGENTS.md) | The steps of a change, for people and for coding agents |

## License

[Apache 2.0](LICENSE).
