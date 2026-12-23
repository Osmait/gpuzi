# ADR 0028: input methods

Status: accepted, 2026-12-19. Evidence: `src/runtime/field_test.zig`, `tests/faults/typing.zig`.
Closes: nothing.

Chinese, Japanese and Korean have more letters than a keyboard. An input method is a program that gets the keys
and turns them into text: first it shows the sounds, then the person chooses the word. Without it nobody can
write those languages in an app, whatever its fonts are.

## Decision

1. **We speak `text-input-unstable-v3`**, version 1. It is what Hyprland, Sway, GNOME and KDE have, and what
   Fcitx and IBus use through them. The description of the protocol comes from the package `wayland-protocols`,
   which we already need.
2. **What is composed is not input, but a state**: the last one takes the place of the one before, wherever it
   waits in the queue, and it always has a place there. What is written is input like a key, in its order, and
   only with the focus.
3. **`Frame` keeps what is composed**, for the element with the focus. The field only shows it, where it would be
   written and instead of what is selected. Its text, its undo and the app know nothing until it is written.
4. **It ends when the text goes on somewhere else**: another field, a press in the text, the window without the
   focus, or input that was lost. It is not written. `Writing.session` changes, and with that the input method
   starts again too.
5. **An answer from before that does not count.** Each answer says what the input method had seen, and one that is
   older than this field would write in the wrong place.
6. **The input method is told only when nothing waits in the queue**, because what waits may give the focus to
   somebody else.
7. **Of a private field it knows that it is a password**, so that it neither learns nor shows it.
8. **Nothing is told about the text around the caret**, so it cannot ask to erase some of it.

## Why

- If the field kept what is composed, every element that writes would have to know when to forget it, and one that
  did not would show it again when the focus came back.
- If it were part of the text, the app would search for half a word, and undo would go through each sound.
- Joining the two kinds in one event would need a place in the queue for a text of any length.

## Consequences

- **Some Korean and Vietnamese input methods correct letters that are already written.** They need point 8, and
  without it they compose instead, which all of them can do. It can be added without changing the rest.
- Up to 256 bytes are shown while composing, and up to 3 KiB are written at once. A longer text is left out
  whole, and the log says so (ADR 0087).
- A text that would not fit in the field is not shown while composing, and is refused when it is written.
- The window with the words to choose from belongs to the input method, and its look too.
- In a desktop without the protocol the keys write as always.
