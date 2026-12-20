# ADR 0025: writing in a field

Status: accepted, 2026-12-19. Evidence: `src/elements/editor.zig`, `src/runtime/field_test.zig`,
`src/core/texts_test.zig` and the check `examples.search.keyboard_only`.
Closes: nothing.

ADR 0020 brings a key to the element that has the focus. This says what a field does with it, and how it
shows where one is.

## Decision

1. **A field is an entity with its own view** (`TextField`, the first thing in the layer `elements`). A letter
   describes and shapes the field, and nothing else of the window.
2. **`Editor` is the text, the cursor and what is selected**, with no window around. Its text is always good
   UTF-8 on one line, and the cursor is always between two characters as a person sees them. A random test
   checks both after each step.
3. **A text that does not fit is refused whole**, also a pasted one. Half of a text looks right and is not.
4. **What a field does has names** (`TextAction`), and `text_shortcuts` gives them the usual keys. The shortcuts
   of the app go first, so it can change them.
5. **A field tells the app with a handler that runs when the field has finished** (`Context.tell`). So the app
   can read the field, and change it. One handler can start 32 others, also through the ones it starts. More
   is a circle, and it stops the program with a message.
6. **Each glyph knows how many bytes it stands for**, in two bytes that were free. From that come the place of
   the cursor, what is painted behind the selection and the letter under the mouse, with both directions of
   writing. Inside of letters that are joined, such as "fi", the place is as far as the bytes say.
7. **A text with a cursor moves sideways inside its box**, as little as possible and without leaving a gap.
8. **The mouse asks the text that the app has now**, not the one that is on the screen. It is the only exception
   to A3: the place may be wrong by one letter if the text changed within the last frame, and keeping the
   glyphs of each frame for that would cost more than it is worth.
9. Two presses within 400 ms and 4 units are a double one.
10. **A field remembers its last 64 steps** (`History`, added in phase 5). A step is a word that was written, some
   letters erased one by one, or one thing done at once, such as pasting. It keeps the bytes that left and the
   ones that came, in a room of twice the size of the text, so any step fits. When it is full the oldest are
   forgotten. If the app writes the text itself, there is nothing to undo.

## Why

- A letter is the change that happens most often, so it must touch as little as possible. With a view of its
  own, a field of 60 letters answers in 0.03 ms.
- An editor without a window can be tested with thousands of random steps, and that is how the two rules of
  point 2 stay true.
- If the field kept its text in the app, each app would have to write again the rules of the cursor.

## Consequences

- The left arrow goes to the letter before, which in Arabic is on the right. Most toolkits for Linux go by
  what is seen. It can change without touching anything else.
- The cursor does not blink.
- Chinese, Japanese and Korean are written with an input method (ADR 0028).
- A field is one line with up to 16 KiB. An editor of several lines will need to keep its lines: with 10,000
  letters, one more takes 2.5 ms.
- The middle button does not paste yet, although `platform` can.
