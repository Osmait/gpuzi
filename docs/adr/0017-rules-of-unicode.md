# ADR 0017: the rules of Unicode are ours

Status: accepted, 2026-12-19. Evidence: the checks `text.unicode`, `text.emoji` and
`text.unicode_tables`, and the system `text` of the simulator.
Closes: nothing.

ADR 0015 decided that directions, line breaks and graphemes are ours. This says which rules are here, where
the tables come from, and what was left out.

## Decision

1. `src/text` implements Unicode 18.0.0: UAX #9 complete, the default rules of UAX #14, and the graphemes and
   words of UAX #29. Every official case passes, and none may be skipped.
2. **Sentences are not here.** Nothing in the plan selects or moves by sentences.
3. One lookup gives everything about a character, in 8 bytes. A tool makes the tables from the files of
   Unicode, which are in `tests/unicode`. They take 58 KB in the program.
4. What splits a text is an iterator over bytes. It reads each character once, keeps a few of them and needs
   no memory. Bytes that are not UTF-8 are read as U+FFFD and never stop anything.
5. Only directions need memory, 19 bytes for each character of the longest paragraph, reserved in `init`. A
   longer paragraph is an error, and the caller decides what to show.
6. `analyze` stops after the first paragraph and says how long it was. So nobody else has to know what ends a
   paragraph.
7. Directions work on the whole paragraph, and order on each line. Mirrored brackets (L4) and the marks of
   text from right to left (L3) are left to HarfBuzz.
8. UAX #24 gives advice and no exact rules for splitting by scripts. What we do is written at the start of
   `src/text/script.zig`: what several scripts use joins what is before it, a bracket that closes goes with
   the one that opened it, and characters without a script split nothing.
9. Whether something is drawn as emoji is decided for a whole grapheme. The selectors in the text win over
   the default of the character.

## Why

- The rules are a few hundred lines, and the official files say exactly when they are wrong. There are more
  than 880,000 cases.
- The work has to grow with the length of the text and with nothing else, because a text may come from
  anywhere. For directions, each bracket and each isolate is matched once, in the same pass that reads it.
- The official cases are short and say nothing of limits, broken bytes, several paragraphs or lines inside a
  paragraph. The simulator covers that, with the rules written a second time and slowly.

One window of text, 14,400 characters in 60 lines, in one thread of a Ryzen 5 5600X that was also doing
other work. The median of 2,000 times, in milliseconds:

| Text | Directions | Line breaks | Graphemes and emoji | Scripts | Words | All but words |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| English | 0.06 | 0.14 | 0.06 | 0.10 | 0.08 | 0.38 |
| Arabic with numbers | 0.23 | 0.16 | 0.09 | 0.16 | 0.09 | 0.65 |
| Japanese | 0.11 | 0.27 | 0.12 | 0.21 | 0.11 | 0.72 |

Shaping a window of text took 0.72 ms in `text_cost`. Together they stay below the 2 ms of the budget.
`zig build measure-unicode` prints them.

## Consequences

- Thai, Lao, Khmer and Burmese are only broken at spaces, and their words are not found. That needs a
  dictionary. Chinese and Japanese words are not found either: each Chinese character is one.
- The limit of brackets comes from the standard: with more than 63 open at the same time, none of that text
  has a pair.
- A text with nothing but marks is one grapheme, as long as it is. Whoever keeps graphemes needs a limit.
- A new version of Unicode changes rules as well as tables. `tests/unicode/README.md` says what to do.
- Nobody publishes cases for scripts. They are only checked against our own rules.

## Revisit if

- An app needs Thai, or words in Chinese or Japanese.
- An app needs what CSS calls `line-break` and `word-break`.
