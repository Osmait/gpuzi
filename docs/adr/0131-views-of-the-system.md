# ADR 0131: views of the system inside of a window

Status: accepted, 2026-12-24. Evidence: `W9` in the plan.

Closes: nothing.

## Decision

1. An element with `Image.native_view(index)` keeps the place of one of up to four views of the system. gpuzi
   paints nothing there.
2. `context.show_native_view(index, view)` gives it an `NSView`. gpuzi keeps it until another one comes, or
   null.
3. After each frame the window puts the view where its element was in that frame, cut as the element is. It is
   over all that the window paints, also over what floats inside of it. A popup of the desktop is over the
   view.
4. The system draws it, and gives it its clicks and its keys. A screen reader finds it in the window.
5. On Wayland nothing is seen, and the call does nothing else.

## Why

- **A page of the web, a map or the player of the system are too large to write again**, and on a Mac they
  come as views.
- **It has its name among the images**, as a video has (ADR 0130), so the layout, the lists and the clips know
  nothing new.
- **It goes over and not between.** The window is one layer that Metal draws. To paint over a view there would
  have to be a second one, with what comes after it, for every window that has a view.
- **There is no such thing on Wayland.** A program can put its own surface inside of the one of the window,
  but the toolkits that have a page of the web do not give one to somebody else.

## Consequences

- Corners, opacity, a pose or a transition do nothing to the view. While its element moves, the view goes one
  step behind or ahead of the frame, because the system shows both on its own.
- Who asks for a place and gives no view sees what is behind it.
- A view that has the focus of the system hears the keys, and the shortcuts of the app do not. It ends with a
  click in the rest of the window.
- The place is a test on both systems with a window that shows nothing, and with a real `NSTextField` on a
  Mac. No one has looked at a page of the web in a window of gpuzi yet.
