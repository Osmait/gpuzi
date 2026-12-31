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
  elements     text fields, controls, menus, title bar
     │
    core       entities, views, reconciliation, focus, events
  ┌──┼────┐
layout text scene
  └──┼────┘
    stdx       pools, allocator with phases, generator, assert

platform → wayland | x11 | macos | windows | headless        gpu → vulkan | metal | recorder
```

| Layer | State |
| --- | --- |
| `stdx` | `assert`, `Pool`, `PhasedAllocator`, `Prng` |
| `layout` | `Engine`: flexbox that works out again only what a change reaches (ADR 0011) |
| `text` | `Composer`: from bytes to glyphs (ADR 0015 and 0017). `Lines` and `GlyphStore` (ADR 0018) |
| `scene` | `Scene`: the list of shapes of a frame, in paint order (ADR 0004). The readers of images (ADR 0049 and 0061), and drawings (ADR 0060) |
| `core` | `Store` with the entities (ADR 0012), `Frame` with the tree and what is seen (ADR 0014) |
| `platform` | `EventQueue`, the windows `WaylandWindow`, `X11Window` (ADR 0134), `MacWindow` (ADR 0093), `WinWindow` (ADR 0141) and `HeadlessWindow` (ADR 0013), `Clipboard` (ADR 0022 and 0056), and what is dragged between programs, `DropNews` (ADR 0057). `Sources`: the time of day and other programs (ADR 0023) |
| `gpu` | `Window` and `Offscreen`, with Vulkan or with Metal, and `Recorder` for tests. Each has `Glyphs`, the atlases (ADR 0016), which start small and become taller (ADR 0160) |
| `runtime` | `App`, `Loop`, and `Ui`, which joins a `Store` and a `Frame` |
| `elements` | `TextField` and `TextArea`, with `Editor` and `History` to undo (ADR 0025). Controls, menus and the title bar. Built only with what any app has |

`layout`, `text`, `scene`, `core` and `elements` are deterministic: the same events give the same
result. Time, input, tasks and chance reach them only through the event queue.

## From the start to the first frame

1. `Ui.init` reserves everything that the limits say, and loads the list of fonts. What nobody wrote in yet takes
   no memory (ADR 0072 and 0084).
2. `App.init` opens the window. A thread opens the GPU, which is the longest part (ADR 0083).
3. `App.run` describes and draws the first view meanwhile. Its glyphs wait in memory of our own.
4. In Wayland, the processor paints that first frame, and the window shows it while the GPU opens (ADR 0159).
5. When the GPU is open, the images of the window and the pipeline are made at once (ADR 0073), and the frame
   goes. What failed while opening is an error of `App.run`.

## From a click to the screen

`Ui` in `src/runtime/ui.zig` joins the parts. `examples/lights.zig` is an app that uses it.

1. `WaylandWindow` writes what happened in the `EventQueue`. `Loop` takes at most 256 events per turn.
2. `Ui` looks up the place in the last frame that the compositor took, which is what the user sees, and
   finds a `Handler`. Letting the button go over the same handler is a click. Anything else cancels it.
3. `Store` runs that function of that entity. It changes entities and marks their views.
4. `Frame` describes only the marked views, compares them with the tree, and lays out and paints what
   changed. A whole window is written once, to a second scene that takes the place of the first only if
   everything fitted (ADR 0035). If something does not fit, the window stays as it was and the app is
   told.
5. The scene goes to the GPU. The frame starts to answer clicks when the compositor takes it. If it was
   lost, it is drawn again.
6. What did not change since the last frame is not worked out again: neither the pixels of each shape (ADR 0077)
   nor the commands for the driver (ADR 0076). A frame that would show what is on the screen already is not sent
   (ADR 0150).

When nothing changed, the loop sleeps and draws nothing. An element may have another fill under the mouse
(`hovered_fill`, ADR 0029). Then `Frame` only paints again the views where that changes, without asking the
app.

When the whole window has to be put together again, the views that nobody sees are skipped (ADR 0030),
eight at a time when they are one after the other (ADR 0033). The ones that did not change nor move are taken
from the frame before, with all that is inside (ADR 0085).

A view that nobody shows any more is kept with all that it has inside, while there is room for it. If
something shows it again it goes back to its place without being asked (ADR 0031).

## From a key to the screen

The frame callback of the compositor sets the pace: one frame for each refresh (ADR 0002). A key or a button
that changes something does not wait behind a frame that has not been shown yet. Its answer takes the place of
that frame, once for each refresh (ADR 0032).

A window that changes its size asks for images with room for the next sizes, and the compositor shows the
part that is drawn (ADR 0034).

## From a key to the app

1. `Keyboard` hears the place of the key. `Keymap` turns it into a stroke, for shortcuts, and a text, with
   the dead keys already joined. `KeyRepeat` says when it has to be told again (ADR 0022).
2. The `EventQueue` gives all of it to the app in one event, in order with the mouse.
3. `Clipboard.write` copies. `Clipboard.read` only asks: the text arrives later, in the same queue, and
   `Loop` gives it to `View.clipboard`.
4. `WaylandWindow.wait` sleeps on the compositor, on the pipes of the clipboard and until the next
   repetition, all in one `PollList`. When nothing is held or copied, only the compositor wakes it.

## From bytes to letters on the screen

`examples/counter.zig` writes in three directions.

1. A view gives an element some bytes. `core` copies them and compares their hash with the one it had.
2. If they changed, `Composer` splits them by direction, script and font, and HarfBuzz turns each piece
   into glyphs. Each glyph remembers whether a line may end after it. This is the last step that may
   refuse the frame.
   What HarfBuzz answered is kept in a ring (`src/text/kept_glyphs.zig`), so a text that comes back to the
   screen, or that is in many rows, does not reach it again.
3. The layout asks how wide the text is, and how tall it is at some width. That is when lines are made.
4. The scene of `core` gets the name of each glyph and its place, in the units of the app.
5. `src/runtime/ink.zig` knows the scale of the screen. It looks for the picture of each glyph in the atlas,
   and has FreeType draw the ones that are not there.
6. The new pictures travel to the GPU with the frame that uses them first. If there are too many, the rest
   come with the next one.

An app may bring its own fonts (`Ui.Options.fonts`). The fonts of the computer give what they lack.

A text of more than 512 bytes is kept in sections, so a letter in a long one shapes only the lines next to it
(ADR 0067).

## From a file to an image on the screen

1. `load_image` looks at the first bytes and reads PNG, JPEG, WebP, GIF, BMP, TIFF, ICO, PNM or SVG with code
   of `scene`. No library does it, and a damaged file is an error (ADR 0049, 0061 and 0125).
2. A photo goes to the atlas of pictures in pieces, only those that are seen, a few in each frame.
3. One that moves reads its next frame when it is due. When nobody sees it, nobody wakes up.

What an app draws by itself (`Builder.open_drawing`) becomes strips of covered pixels, worked out by the processor
and kept in the atlas of the letters (ADR 0060). Several threads share a frame with very many of them (ADR 0158), and
a graphics card with its own memory works out the long lines that change in each frame (ADR 0161).

## What moves

An animation is a view that asks for the next frame while it is described, and reads its values from the time of
the queue (ADR 0039). When no view asks, the window sleeps.

## Several windows, and what floats

An app has up to 16 windows with one connection, one GPU and one `Store`. Each has its `Frame`, its images and
its atlases (ADR 0041). A menu or a list that opens is an element that floats. The compositor shows it in a popup,
which may leave the window (ADR 0038).

## From another program to the app

`examples/bar.zig` speaks with Hyprland, and shows the time.

1. `WaylandWindow` waits for the compositor, the clock and the sockets at once, until the next timer is due.
2. `Channels` reads what there is into the room of each channel, and `LineBuffer` puts whole lines in the
   `EventQueue`. If the queue is full, it stops reading.
3. `Loop` takes the events in order. First it tells `Ui` what time it is, and the timers that were due run.
4. `Ui` gives each line to the function that listens to its channel. It reads it with `context.told()`.

With `.sources.is_scripted` nothing is opened, and a script says what would have come.

## From a screen reader to the app

Somebody who does not see the window hears it, and may use it too (ADR 0054).

1. `Voice` asks the desktop whether a reader is on. While there is none, nothing else happens.
2. At the end of each turn, `Loop` asks `Ui` to `speak`. `ScreenReader` tells what changed where the focus is
   (`atspi/news.zig`), and answers what was asked (`atspi/answers.zig`).
3. Both see the window through `core.Reading`, which goes over the frame that was laid out last.
4. What the reader wants to be done comes back as `Event.asked`, and `Ui` does it as if it were the person.

## Writing with an input method

In Chinese, Japanese and Korean another program sits between the keyboard and the app. The desktop joins them.

1. At the end of a turn, `Loop` asks `Ui` where somebody writes, and `WaylandWindow` tells the desktop. `Frame`
   answers with the place of the caret, so that the words to choose from appear next to it.
2. What is being composed comes back as `Event.composed`. `Frame` keeps it for the element with the focus, and
   `TextField` shows it underlined. The text of the field has not changed.
3. What was written comes as `Input.text_written`, and goes the same way as the letters of a key.

When the focus goes to another field, what was being composed is gone, and the input method starts again (ADR 0028).

## Doing again what somebody did

`Options.recording` gets all that the loop takes from its queue, and what became of each frame. After closing,
`Recording.contents` gives the bytes for a file. `HeadlessApp.replay` does the same again without a screen, in an
app that starts as that one did. Try it with `search --record FILE` and `search --replay FILE`.

What is pasted is not there, nor what is written in a private field. The rest is, also what other programs say
(ADR 0027).

## Looking inside an app

The inspector (`src/runtime/inspector.zig`) describes every view again when somebody looks, in memory that is free
between frames, and paints its panel in a frame of its own (ADR 0063). It says what each view takes of the limits
(ADR 0064), and goes back to earlier moments of the state (ADR 0066). `Reload` takes the code of the views from a
library that was compiled again, if both agree on their memory (ADR 0065).

## Starting a layer

1. Write its decision record: what it is for, and why no layer of today can do it.
2. Create `src/<layer>/<layer>.zig` and set `.implemented = true` in the table.
3. Add a system for it to the simulator, and faults that the system must notice.
