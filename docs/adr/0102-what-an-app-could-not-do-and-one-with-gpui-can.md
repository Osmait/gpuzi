# ADR 0102: what an app could not do, and one with GPUI can

Status: accepted, 2026-12-24. Evidence: the tests of `core`, `platform` and `runtime`, and `tests/portals`.
Closes: nothing.

## Decision

An app of some size was moved from GPUI to gpuzi, and its calls were counted. Four things that it uses had
no way to be said. Now they have one:

1. **`Text.Marks.lines_max`** shows only the first lines of a text, and takes only their room. With
   `has_ellipsis` the last one ends in "…", also when its own letters fit, because more follows. A text with
   a caret has all its lines.
2. **`Paint.fit`** says what an image does in a box of another shape: `.fill` stretches it, as until now,
   `.contain` shows it whole, and `.cover` fills the box and cuts two of its sides. The round corners are
   those of what is seen.
3. **`Paint.pressed_fill`** is the fill of an element while the left button that went down on it is held and
   the mouse is over it. As `hovered_fill`, it is painted without describing anything.
4. **`context.open_file` and `context.show_in_folder`** open a file in the program that the person has for
   it, and show where it is. On Linux both go to the portal `OpenURI`, on a Mac to `NSWorkspace`.

The portal takes the file open and not its path, so the bus now carries descriptors. It says so in the
greeting (`NEGOTIATE_UNIX_FD`), and each one leaves with the first byte of its message. A bus that takes
none gets everything else, and the file is opened by nobody.

## Why

- The limit of lines is in `Marks` and not in `Style`, because every element pays for what its style has and
  few texts need this. With it in `Style` the memory of the elements passed its budget.
- The app could give an image the proportions of its box, but not cut it: a photo as a round avatar was not
  possible. Cutting has to be done where the pixels are made, so that the corners are those of the box.
- `open_link` refuses `file://`, and so does the portal, so there was no way around it.
- With a path the portal could open another file than the one that the app saw, and one in a sandbox has
  other paths.

## Consequences

- What the desktop does with the file is not told, as with `open_link`. A file that is a program may be run:
  the app has to know where its paths come from.
- A finger does not show `pressed_fill`, as it does not show `hovered_fill`.
- At most four files wait for a bus that does not read. One more is not opened.
- The size of an image that covers its box is at most the largest side that is painted. One that is some
  hundreds of times longer than wide is then stretched along it.
