# ADR 0039: animation describes again with the time of the queue

Status: accepted, 2026-12-20. Evidence: the checks of U5, when they pass.
Closes: nothing.

## Decision

1. **An animation is a view that is described again at each frame.** A `core.Transition` holds where a
   value goes from and to, when it started and for how long. It gives the value at a time with an
   easing, and says whether it is still moving. It works for numbers, points and colors, so fills,
   opacities and places move with the same code. The view keeps its transitions in its state, starts
   them in a handler, and reads them while it describes itself.
2. **The time is the one of the queue.** `Context.now_ns` is the time of the last event, which the
   timers already use (ADR 0023). A frame of the screen is an event with its time, so a recording
   replayed gives the same values in the same frames. Nothing in `core` looks at a clock.
3. **A view that moves asks for the next frame.** `Context.next_frame` while describing marks the view
   to be described again when the screen next wants a frame. Then the window asks for that frame
   instead of waiting for an event. When no view asks, the window sleeps: it asks the compositor for
   nothing and wakes only with input.
4. **Opacity is resolved while describing.** `Element.opacity` multiplies the alpha of what the element
   paints and of every element inside it in the same view, and is applied as it is painted, so what
   is clicked stays the same. A view shown inside it keeps its own colors: views are described and
   painted apart (ADR 0001), and fading through them would make each frame of a fade repaint every
   view inside. A view that fades passes its opacity to the views it shows, if they should fade too.
5. **Places move through the layout.** A transition of a place gives a margin or an offset of the style
   at each frame. The layout of a view that moves runs at each frame, as with any other change.

## Why

GPUI animates by drawing an element again at each frame with the time since it started, and asks for
the next frame while it moves. Doing the same over the frames that gpuzi already builds keeps one way
to change what is seen: a frame of an animation is a frame like any other, so the incremental repaint,
the simulator and the replay already cover it. A separate animation system inside the tree would need
its own state per element, its own repaint and its own model in the simulator.

## Consequences

- A view that moves is described, laid out and painted at each frame. Views beside it are kept.
- The duration of a frame is the time between frame events, so an animation ends on time even when
  frames are late; it does not slow down with them.
- An app may move anything it can describe, not only fills, opacities and places.
