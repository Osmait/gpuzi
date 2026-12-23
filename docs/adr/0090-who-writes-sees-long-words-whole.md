# ADR 0090: Who writes a long word sees all of it

Status: accepted, 2026-12-23. Changes one sentence of ADR 0018.

Closes: nothing.

## Decision

- A text whose `marks` say `breaks_words` breaks a word that is wider than the line, between two letters. The word
  goes to a line of its own first, and is only broken if it does not fit there either. Every line has at least one
  letter. The smallest width of that text is its widest letter.
- `TextArea` always says it. Every other text is as before: a long word sticks out (ADR 0018).
- The spaces at the end of a line go with the paragraph (rule L1 of UAX #9). Where it goes from right to left they
  hang to the left of the line, and move no letter. A space with a mark on it is not empty, so it is drawn.

## Why

Who pastes a link in a narrow area wrote from there on without seeing the letters or the caret, and the input method
opened its list outside of the area. For a text that is read, the word that sticks out is what a web page does. For
one that is written, a web page breaks it too.

It is in `marks` and not in the style, as `marks` is for a text that somebody writes. The style of every element of
an app has no byte left without passing the limit of memory for descriptions, and this is for a few texts.

The caret of a text from right to left was as far from its letter as the spaces at the end are wide, because the
line was painted without them and the caret counted them.

## Consequences

- The official cases of Unicode for directions also go through `Composer`, `Lines` and `letters_of`, which is what an
  app uses. Before this only the tables of the rules were checked, and the app put its lines in another order.
- A press to the right of a line that was broken goes before its last letter, as with any other line that wraps.
