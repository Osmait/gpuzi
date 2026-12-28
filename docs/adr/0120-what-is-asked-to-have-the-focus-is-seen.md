# ADR 0120: what is asked to have the focus is seen

Status: accepted, 2026-12-24. Evidence: the tests of `src/core/scroll_test.zig` and `src/core/texts_test.zig`.

Closes: nothing.

## Decision

1. What gets the focus because the app or a screen reader asked is scrolled to where it is seen, as what Tab
   comes to. This adds to point 8 of ADR 0021.
2. It happens after the next layout, and not at once.
3. In a text that somebody writes, it is the caret that is shown, and not the start of the text.
4. A caret that was seen is still seen when what scrolls around it gets smaller, as with its window. One that the
   person scrolled away from stays where it is.

## Why

- **An app that goes to the first wrong answer of a form** left the person writing in a field that nobody saw.
- **After the layout**, because the same function usually says what is wrong too, and that moves the form. At
  once, the field could end out of sight.
- **The caret**, because an editor may be taller than what is around it, and its start says nothing.

## Consequences

- When something in the window scrolls, asking for the focus builds one more frame, also if nothing moves.
- An app that asks for the focus of what the pointer comes over scrolls to it when only a part of it is seen.
