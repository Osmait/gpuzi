# Fonts for the tests

Pieces of three Noto fonts, so that the tests draw the same on every computer. They were cut on 2026-12-19
with `pyftsubset` 4.69.1 from the packages `noto-fonts` 2026.12.01 and `noto-fonts-emoji` 20260924 of
Arch Linux, keeping all the layout features and removing the hinting.

| File | From | Characters |
| --- | --- | --- |
| `latin.ttf` | Noto Sans Regular | Latin, Vietnamese, combining marks and punctuation |
| `arabic.ttf` | Noto Sans Arabic Regular | Arabic and some letters of Persian and Urdu |
| `emoji.ttf` | Noto Color Emoji | A few emoji, with keycaps, a flag, skin tones and a family |

`bits.otb` is not a piece of any other. fontTools 4.69.1 wrote it for the tests: the characters of ASCII, each one the
same block of 8 by 12 pixels in black and white, in a table `EBDT` for 16 pixels and with no outlines.

Copyright 2022 The Noto Project Authors (https://github.com/notofonts) and 2022 Google Inc. They are under
the SIL Open Font License 1.1, which is in `OFL.txt`.
