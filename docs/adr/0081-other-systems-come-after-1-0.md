# ADR 0081: other systems come after 1.0, and the interface is made ready for them before

Status: accepted, 2026-12-22. Evidence: none; it is a decision of the maintainer.
Closes: nothing.

## Decision

1. **1.0 is for Linux with Wayland.** Windows and macOS come after it, and in that order.
2. **Before 1.0 the interface is read with both in mind [V5].** What is only of Linux gets a place of its own,
   or a name that means the same in the three. It is a review of names and types. No code for another system
   is written.
3. **A decision record with what was changed, and what was left on purpose, closes it.**

## Why

- After 1.0 an app must not break because gpuzi learned another system. Moving a name costs little today.
- Each system brings its own windows, keyboard, fonts, input methods, dialogs and screen reader, and its own
  tests. With three at once, none would be measured and tuned well.
- Windows goes first because it has Vulkan. macOS needs one more way to draw, with Metal, or a library that
  turns Vulkan into it.

## What a first reading of `docs/api.txt` found

| Name | What it has of Linux |
| --- | --- |
| `App.Options.layer`, `Layer` | A part of the desktop is a protocol of Wayland. Windows and macOS have less than it says |
| `WindowCommand.raise` | It takes a token of Wayland, and only the runtime uses it. An app has no use for it |
| `App.Options.loader`, `.validation` | They are of Vulkan, which macOS does not have |
| `Ui.Error.NoFontconfig` | Fontconfig is how Linux finds fonts |
| `DesktopOptions.address`, `VoiceOptions.address`, `.readers` | They are of D-Bus, and only tests give them |
| `Ui.open_channel_pair`, `Channels.open_pair` | They give the number of a file, which on Windows is something else |
| `testing.Key` | Its numbers are those of the keyboard in Linux |
| Shortcuts such as `"ctrl+s"` | On macOS the usual key is command. There is no name for "the usual one" |

`IconFinder`, `Notice`, the dialogs of files and `Paths` name nothing of Linux: a system without one of them can
say that it found nothing.

## Consequences

- V5 waits in phase 12, and `zig build gate` says so when its turn comes.
- `Out of scope until 1.0` in the plan does not change.
