# ADR 0022: the keyboard and the clipboard

Status: accepted, 2026-12-19. Evidence: the system `queue` of the simulator, `tests/faults/typing.zig`, the
keyboards of `src/platform/keymap_test.zig`, and one session in a separate Hyprland, described below.
Closes: nothing.

ADR 0020 says what a key is for the app. This says how `platform` gets there, and how a text goes from one
program to another without trusting the other one.

## Decision: the keyboard

1. **The layout comes whole from the compositor**, so xkbcommon gets no directory of the system. A machine
   without `xkb-data` still writes. A layout that is broken changes nothing: the last good one stays.
2. **Shift is part of a stroke** when the key has a small and a capital letter, or when it did not change the
   symbol. `shift` and `=` is the stroke `+`. AltGr is never `alt`.
3. **The keys of the keypad are the same** as the others for a shortcut, and `shift+tab` is a tab.
4. **The key that a dead key waits for has no stroke**: the `a` of "á" is not the shortcut `a`. One that
   cannot be joined writes nothing and is used up, as xkbcommon says. A command, or leaving the window,
   forgets the dead key.
5. **The table of dead keys is the one of the language of the user**, or the one of `en_US.UTF-8` when that
   language has none or is not UTF-8. Without any, the app says so once and goes on without accents.
6. **A text longer than 16 bytes** is one `key_pressed` and then `key_repeated` without a stroke, cut between
   letters.
7. **A key repeats while the queue says that it is held.** The release, the focus that leaves and the `reset`
   of an overload all change that state, so none of them needs a rule of its own. Any other key that goes
   down also ends it, and that includes `shift`.
8. **At most one repetition for each wait.** After a stall the missed ones are gone.
9. **A repetition has the modifiers of its moment**, and does not touch a dead key that waits.
10. **What was held before the window got the focus** is not told and does not repeat.

## Decision: the clipboard

1. The app has a `Clipboard` with `write` and `read`. Nothing in it mentions Wayland.
2. **The answer to `read` is an event** with its own place in the queue, like the size and the close request.
   So it always arrives, also after an overload. There is one at a time.
3. The text of an answer is in memory reserved at the start, and stays until the next `read`.
4. **1 MiB, or nothing.** A longer text is refused in both ways. A piece of a text looks right and is not.
5. **Another program has 10 seconds** for a whole text. Then the answer is `too_slow`. Only our end of the
   pipe never waits. The other one is as usual, because simple programs would lose the rest of the text.
6. **A text that leaves is put in the pipe at once**, after making the pipe as large as the text. If the system
   refuses, it leaves in pieces. Only then can something new that is copied cut the old text, for a program
   that still has not read it.
7. SIGPIPE is held back in this thread while it writes. The signals of the process belong to the app.
8. **What was copied here is pasted from our memory** until the keyboard leaves the window or somebody else
   copies. The compositor takes a moment to offer it, and `ctrl+c`, `ctrl+v` would give the old text.
   Afterwards it goes through the pipe, as for anybody.
9. The primary selection, which the middle button pastes, is the same code with the other protocol.
10. Only text. Dragging over the window is let go.

## Why

- The queue already decides what is held. A second list of held keys would one day say something else.
- With `repeat_info` the desktop leaves repetition to each program, so somebody has to have a clock.
- Reading in a thread of its own would need a lock and a way to stop it. One more descriptor needs neither.
- Closing a pipe looks to the other program like the end of the text. That is why it has to be large.

## Exceptions to "nothing is reserved after `init`"

| Who | When | How much |
| --- | --- | --- |
| xkbcommon | The compositor sends a layout | Some 170 KB, and 1 to 2 ms. The text of one may have 1 MiB |
| xkbcommon | The first keyboard appears | Some 140 KB for the dead keys, and 2 to 5 ms |
| The kernel | A text is copied by another program | Up to 1 MiB for each pipe, until it is read |

The numbers are from a loose program on the computer of the maintainer, busy with other work, with three
layouts in one text of 41 KB. They are an idea and not a measurement of the protocol.

## What was seen in a real compositor

Hyprland 0.57 in a session of its own, on 2026-12-19, with a small program that writes what it hears:
letters and accents; `ctrl`, `shift` and arrows; a key held for one second, with 600 ms and then 40 ms;
copying to `wl-copy` and `wl-paste` and back, with exactly 1 MiB and one byte more; the middle button; two
windows of gpuzi that paste from each other; and an owner of the clipboard that was stopped, which gave
`too_slow` while the window went on writing. Without `xkb-data` in the computer it still wrote "é". The keys
came from a virtual keyboard, because such a session has no real one.

## Consequences

- The app reserves 3 MiB more: one for what arrives and one for each text that leaves. The budget of the
  phase counted only the first. `Limits.clipboard_bytes_max` makes them smaller.
- What is typed right after `ctrl+v` may arrive before the pasted text.
- A `ctrl+v` held down asks again while it repeats, unless the app looks only at `key_pressed`.
- `EventQueue` has five single events instead of four.
- A compositor that cuts the file of the layout while it is read can still kill the app.

## Revisit if

- Somebody needs to paste pictures, or to drag.
- People miss that holding a letter and pressing `shift` goes on in capital letters.
