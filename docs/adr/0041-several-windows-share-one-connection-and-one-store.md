# ADR 0041: several windows share one connection and one store

Status: accepted, 2026-12-21. Evidence: the checks of several windows in phase 7, when they pass.
Closes: nothing.

## Decision

1. **An app may have up to four windows.** It says how many in `init`, with the limits of each, and
   everything that a window needs in memory is reserved then (D5). A window that closes leaves its
   room for the next one that opens. The first window is the app: when it closes, `run` returns.
2. **The connection is one, the surfaces are many.** What `WaylandWindow` holds today is split in
   two. The connection has the display, the globals, the seat, the clipboard and the input method.
   Each window has its surface, its viewport and scale, its toplevel, its frame callback, its popups
   and its size. A layer, such as a bar, is still a window of its own kind.
3. **Every event says its window.** The queue keeps one byte more. The pointer belongs to the window
   that it entered, and the keys to the one that has the keyboard, as the compositor says. What is not
   of a window, such as the clipboard, a timer or a line from another program, has none, and the app
   gets it once.
4. **The device is one, and each window has its own target.** A swapchain, a renderer and the two
   atlases of glyphs and pictures for each window. A small window asks for small atlases. Sharing the
   atlases would save memory, but each renderer would then need the uploads of every window, in the
   order of each one's frames; it is left for when somebody measures that it matters.
5. **The store is one, and each window has its own frame.** A view lives in the store and may be shown
   in any window. When it changes, every frame that shows it is marked, and each window is described,
   laid out and painted on its own. The focus, the hover and the scroll belong to a frame, so each
   window has its own.
6. **One loop drives them all.** It takes the events of a turn and gives each to its window or to the
   app. Then each window whose compositor is ready and that has something new gets one frame. A
   window with nothing new asks for nothing, so a second window at rest costs no frames.
7. **Recordings say the window of each event.** A recording of an app with several windows is
   replayed with them, and a script without a window means the first one, so the recordings and
   scripts of today still work.

## Why

- Upkeep, which phase 7 ports, asks before it deletes. A second window is how a desktop asks, and the
  same app may also show the details of a folder apart. GPUI has several windows; gooey has one.
- One connection is what Wayland expects of an app: one seat, one clipboard and one input method, and
  the keyboard focus moves between its surfaces. Several connections would be several apps for the
  compositor.
- One store keeps the entities as they are: a handle means the same in every window, and a change
  reaches every window that shows it without the app copying anything.
- A frame per window keeps the incremental painting of each one as it is today (ADR 0001): a change in
  one window describes nothing in the other.

## Limits for now

- **A lost device ends an app with more than one window open.** A window that recovers opens the
  device again, and the other windows would be left with objects of the device that is gone. With one
  window open it recovers as before; with more, `run` returns `error.DeviceLost`.
- **Only the first window has popups.** The other windows show what floats inside them.
- **A window opens from a handler.** `Context.open_window` asks, and the window opens after the
  handler, with a few round trips to the compositor.

## Rejected

- **A thread for each window.** The store, the queue and the recording are made for one thread, and
  what happens would depend on how the threads meet.
- **Windows that grow without a limit.** Nothing is reserved after `init` (D5), and four covers a main
  window, a dialog, a second document and a palette.
