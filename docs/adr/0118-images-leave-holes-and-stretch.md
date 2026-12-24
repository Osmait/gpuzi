# ADR 0118: images leave holes, and stretch while they wait

Status: accepted, 2026-12-24. Evidence: the tests of `src/runtime/images_test.zig`, `resized_test.zig`,
`room.zig` and `whole_images.zig`, and the image `pictures_stretched` of `golden.images`.

Closes: nothing.

## Decision

1. An image that is forgotten leaves a hole, and the next one goes to the first hole where it fits. The others
   move only when one is loaded that needs the room of several holes.
2. While the pieces of a photo in its new size arrive, those of the last size at which it was whole are
   stretched. Only where a piece is missing, so nothing is painted twice.
3. A picture may have another size than in the atlas, only if it says so with `scene.Glyph.is_stretched`. For
   every other one that is still a mistake, and the check refuses it.

## Why

- **Closing a hole at once** copied up to all the pixels of the app in the middle of a frame.
- **A new size has all of its pieces new**, and a frame brings a few of them. So a photo was full of holes while
  a person pulled the edge of its window. This adds to ADR 0069 and ADR 0091.
- **The new pieces are shown as they come.** Waiting for all of them needs room for both sizes at once, and the
  usual atlas does not have it.

## Consequences

- A load may still pay for the move. An album of photos of one size never does.
- A photo is less sharp for some frames after its box changes.
- Both sizes share the atlas. When the old pieces take the room that the new ones need, the old ones go.
- One with round corners is always stretched, also with `cover`, or its corners would leave the box.
