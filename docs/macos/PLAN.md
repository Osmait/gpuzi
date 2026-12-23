# gpuzi on macOS: the plan of stage 1

The aim is a window on a Mac, and a list of the places where the public API only fits Linux.

## What is taken as it is

- `stdx`, `layout`, `text`, `scene`, `core` and `elements`, whole.
- `Loop`, `Ui` and `App`. `App` asks `platform` for a window and `gpu` for a target. The ones of a Mac answer the
  same questions as the ones of Linux, so there is no second `App`.
- The event queue, the channels, `Glyphs`, the atlases and `FrameSchedule`, which know no system.

## What is new

| File | What it does |
| --- | --- |
| `src/stdx/objc.zig` | Calls Objective-C from Zig, with types |
| `src/platform/system.zig` | The one place where this layer chooses its system |
| `src/platform/macos/window.zig` | The windows, how they wait, and how they change their size |
| `src/platform/macos/surface.zig` | The class that hears AppKit: mouse, wheel and keys |
| `src/platform/macos/keys.zig` | From a key of a Mac to a `Key`, a `Stroke` and a text |
| `src/platform/macos/run_loop.zig` | Wakes the window when a descriptor has something |
| `src/platform/macos/font_finder.zig` | The fonts of the computer, from CoreText |
| `src/platform/macos/wall_clock.zig` | The minute that changes |
| `src/gpu/system.zig` | The one place where this layer chooses its system |
| `src/gpu/metal/` | The device, the target and the shader, written again for Metal |
| `examples/basket.zig` | A counter and a list, the same source for both systems |
| `tests/macos/` | A window that is used and looked at by a program, and closes by itself |

## In this order

1. The build chooses by its target, and what is portable passes.
2. The simulator runs on the Mac, with a few hundred seeds.
3. Metal draws in memory, and its pixels are checked.
4. The window opens, follows its size and closes.
5. The mouse, the wheel and the keys.
6. The example, the pictures and the report.

## What is left out of this stage

The clipboard, input methods and dead keys, VoiceOver, popups, title bars of the app, dialogs, notices, and loading
code again. The report says what each one would take.
