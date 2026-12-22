# ADR 0056: pictures in the clipboard

Status: accepted, 2026-12-21. Evidence: `clipboard.pictures`, `tests/faults/typing.zig`, and a picture that
went to `wl-paste` and came from `wl-copy` in Hyprland.
Closes: nothing.

## Decision

1. **A picture is copied and pasted as a PNG**, under the name `image/png` and no other. We write it ourselves.
2. **An app asks for what it wants**: `ask_paste` for a text and `ask_paste_image` for a picture. If the
   clipboard has the other thing, nobody is called. Only the last one that was asked for arrives.
3. **What is pasted is bytes until the app loads it.** `context.load_image` reads them, and says no to what is
   not a picture or does not fit. `context.forget_image` gives its room back.
4. **The app says how large a picture may be** with `clipboard_picture_bytes_max`. It is zero by default: then
   nothing is reserved, and pictures are neither copied nor pasted.
5. **Only what is copied on purpose is a picture.** The selection of the middle button is always a text.

## Why

- Every program that copies pictures offers a PNG. Other names would need other readers, which ADR 0040 left
  out.
- The app knows whether a picture is of any use to it. If the framework chose, a text field would have to know
  about pictures.
- A picture is much larger than a text: 16 MiB that are reserved twice are not for an app that has none.

## Consequences

- The PNG that is written is larger than that of other programs: the compression is the fastest one we have.
  A picture of 300 x 200 took 11 KiB, and 1 KiB in the file that it came from.
- Writing it stops the app until it is done.
- Colors are kept multiplied by how clear they are, so one that is half clear may come back one step away. The
  ones that are opaque come back equal.
- An element that shows a picture that was forgotten draws nothing.
- A recording leaves out what is pasted, as it does with a text.
