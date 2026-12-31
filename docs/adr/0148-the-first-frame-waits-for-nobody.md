# ADR 0148: the first frame waits for nobody

Status: accepted

Closes: nothing.

ADR 0149 took the place of point 4.

## Decision

1. **The computer is asked for its fonts in a thread** when the app brings all the families that it names. The
   text of the first frame is of the app, and the fonts of the system are only for the letters that it does not
   have. Who needs one of them waits for the thread. An app that names a font of the system waits at once, as
   before, because its first frame needs it.
2. **On a Mac the first wait of an app with a window does not take events.** AppKit does its own work of the start in the first one, and
   the frame was drawn after it.
3. **The GPU is asked each millisecond only while a frame waits for it.** With nothing to draw, it is asked ten
   times a second whether the last frame got there. Its answer cannot wake up the thread, and the next frame asks
   too.
4. **On a Mac a refresh is left out when the frames wait for each other.** Four frames in a row that wait 2 ms
   or more for their image mean that the queue of the screen is full: it takes one in each refresh, and the app
   gives one too, so it stays full. One refresh without a frame empties it. When that does not help it is tried
   less and less, down to once in 7,200 frames.

## Why

A chat app was compared with its own version in GPUI, on Linux and on a Mac, and lost in what took these four. The
search for fonts took 25 ms, the first wait of AppKit 24 ms. While something moved, the thread woke up each
millisecond of those in which the GPU drew. After one late frame, each one waited 5 to 8 ms for its image until
the app rested, so everything was seen one refresh later. No frame was lost, so only the time of a frame said it.

## Consequences

- The thread writes only in memory that was reserved before it began, so nothing is reserved after the start.
- What the last frame drew may be heard of 100 ms later. Nobody waits for it: whoever draws asks at once.
- The refresh that is left out is one frame less, once.
