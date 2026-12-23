# gpuzi on macOS: the plan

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

## What was left out of stage 1

The clipboard, input methods and dead keys, VoiceOver, popups, title bars of the app, dialogs, notices, and loading
code again. The report says what each one would take.

# Stage 2: to write as on a Mac

One commit for each point, each with a test that was seen to fail without it.

1. `tests/faults/faults.zig` uses the name `platform.Window`.
2. The keys that write: `src/elements/mac_keys.zig`, chosen in `src/elements/elements.zig`.
3. The clipboard, with texts and PNG pictures: `src/platform/macos/clipboard.zig`.
4. Dead keys and input methods: `src/platform/macos/input_method.zig`, and `tests/macos/text_check.zig`, which
   writes in a real window.
5. The end of the session with an app open, and the diagonal pointers.

Left out: VoiceOver, menus that go out of the window, title bars of the app, dialogs, and dragging files.

# Stage 3: what goes out of the window

One commit for each point, each with tests that were seen to fail without it.

1. What floats, in windows of its own: `src/platform/macos/popups.zig` and `src/gpu/metal/popups.zig`, behind what
   `Loop` already asked of Wayland. `tests/macos/popup_check.zig` uses a menu in a real window.
2. The desktop: `src/platform/macos/desktop.zig`, behind the same `Desktop`. `tests/macos/dialog_check.zig` opens two
   real dialogs, which close by themselves.
3. Dragging, in and out: `src/platform/macos/drag.zig`.

Left out: notices, VoiceOver, title bars of the app, the fonts of the system with CoreText, loading code again, and a
signed bundle.

# Stage 4: an app as the others of a Mac

One commit for each point, each with tests that were seen to fail without it.

1. A bundle: `zig build mac-app -Dapp=NAME`, with `tools/mac_app.zig` and an icon that `tools/mac_icon.zig` draws.
2. Notices, for an app with a bundle: `src/platform/macos/notices.zig`.
3. Code that loads again: `src/platform/macos/code_copies.zig`, and `src/platform/macos/file_watch.zig`, which hears
   that the library changed.
4. The title bar of the app: `src/platform/macos/title_bar.zig`, `surface.zig`, and `WindowState.system_buttons`.
   `tests/macos/title_bar_check.zig` uses one in a real window.

Left out: VoiceOver, the fonts of the system with CoreText, and the menu of the app.
