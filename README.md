# gpuzi

A native UI framework for Linux, written in Zig and drawn with Vulkan. State lives in entities
outside the tree, views are described in code, and the tree is retained: the work of a frame depends
on what changed, not on the size of the window.

**Status: 0.8.0, before 1.0.** What the plan builds is there, and what is left is mostly use: apps that people
have open every day, and one that somebody else wrote. `zig build release` lists what 1.0 still needs. A
version may still break something, and then [docs/migrating.md](docs/migrating.md) says how to follow it.

- **Layout and text.** Rows, columns and grids. Text in any direction, with parts of different looks, selected
  and copied also where it is only read.
- **Controls.** Text fields and areas with undo and input methods, buttons, check boxes, switches, sliders,
  lists to choose from, menus and tooltips. All of them work with the keyboard and with a screen reader.
- **Content.** Lists of any length with rows of any height, photos, icons in SVG, and drawings of your own.
- **The desktop.** Several windows, popups, bars, dialogs for files, notices, touch, and files and pictures
  that go from one program to another.
- **Tools.** An inspector that says which line made each box and what each view takes, code that loads again in
  an open window, going back in time, and tests without a screen.

```sh
zig build check                            # after each change, in about a minute
zig build ci                               # every check, before main; the same command that CI runs
zig build release                          # what 1.0 still needs
zig build counter                          # open examples/counter.zig, the smallest app with text
zig build lights                           # open the game of examples/lights.zig
zig build search                           # open the search tool of examples/search.zig, for the keyboard
zig build notes                            # open the editor of notes of examples/notes.zig
zig build chat                             # open the chat of examples/chat.zig, with photos and a chart
zig build gallery                          # open every control, in examples/gallery.zig
zig build shelf                            # open the place to leave files and pictures of examples/shelf.zig
zig build windows                          # open an app with two windows, examples/windows.zig
zig build bar                              # open the bar for Hyprland of examples/bar.zig
zig build measure-rows                     # time a list of 3,000 rows
zig build measure-layout                   # time the layout alone while a window changes its width
zig build measure-text                     # time a window full of text
zig build measure-typing                   # time the answer to a key and to the wheel
zig build measure-frames -- scroll          # time whole frames on the screen; also cursor and row
zig build golden -- check tests/golden     # compare with the reference images
```

It needs Linux with Wayland (X11 is being tried), Zig 0.17.1, `glslc`, and the development files of
Vulkan, Wayland, wayland-protocols, xkbcommon, HarfBuzz, FreeType and Fontconfig. The examples need a
Vulkan 1.3 driver. The images also need the Khronos validation layer and a driver in software, such as lavapipe.

| Read | To learn |
| --- | --- |
| [docs/guide](docs/guide/README.md) | How to make an app with gpuzi, from an empty folder |
| [PLAN.md](PLAN.md) | What was built and why, and what 1.0 still needs |
| [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md) | The layers and what each may use |
| [docs/STYLE.md](docs/STYLE.md) | How the code is written |
| [docs/TESTING.md](docs/TESTING.md) | What is checked, and what to do with an error |
| [docs/BENCHMARKS.md](docs/BENCHMARKS.md) | How gpuzi compares with other frameworks, and who wrote each app |
| [docs/phases](docs/phases) | A page for each finished phase, with examples to play with |
| [docs/adr](docs/adr) | Decisions, with their evidence |
| [AGENTS.md](AGENTS.md) | The steps of a change, for people and for coding agents |

## License

[Apache 2.0](LICENSE).
