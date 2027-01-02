# ADR 0163: two fingers to a side, and a first key that waits

Status: accepted, 2027-01-01. Evidence: the tests `swipe: …` in `src/runtime/swipe_test.zig`, `chords: a first key with
nothing to do alone …` in `chord_test.zig`, and `pointer: fingers that slide …` in `src/platform/pointer.zig`.
Closes: nothing.

## Decision

1. **`on_swipe` is told the whole gesture**: that it begins, each step with how far it is from where the fingers came down,
   and that it ends, with its speed. Who hears `begin` always hears one `end` or `cancel`, also when its element went away.
2. **What it is gets decided once, in the first 4 points.** More down than across is the wheel. Across, what scrolls that way
   under the pointer goes first if it can move. Those first points are not lost: who gets the fingers gets them too.
3. **After that nobody else has them.** What a wide text leaves at its end does not go to the swipe, and what a swipe leaves
   by inertia scrolls nothing.
4. **The system says when the fingers come down and go up**, with `slid`. On Wayland it is the `finger` source and the stop of
   each axis, and on a Mac the phases of the scroll. X11 and Windows do not say it, so there nothing is heard.
5. **A first key whose action alone is `.nothing` waits without a limit**, and takes the key after it, whatever it is.
   `Context.first_key` is the one that waits.

## Why

An app cannot make the gesture out of `on_wheel`: it does not know that the fingers went up, so it cannot finish what they
left in the middle, and the inertia of a Mac looks as if they were still there. It would also take the end of a wide text
for a wish to fold the side bar.

The wait of one second is there because the first key may mean something alone. When it means nothing there is nothing to
wait for, and who presses a prefix and looks for the next key should not write a letter in the middle of a text.
