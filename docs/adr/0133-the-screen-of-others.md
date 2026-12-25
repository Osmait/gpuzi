# ADR 0133: the screen of others

Status: accepted, 2026-12-24. Evidence: `W11` in the plan.

Closes: nothing.

## Decision

1. `context.show_screen(asked, handler)` lets the person choose a screen or a window of another program, in the
   dialog of the desktop. What they choose is one of the four videos of [ADR 0130](0130-videos.md), until the app
   calls `stop_screen` or somebody ends it.
2. The handler hears that it is seen, with its size, and hears again when the size changes. It also hears that
   the person chose nothing, that it does not fit, that it failed, or that it ended.
3. `ui.hear_screens` gives each picture to an app that sends or keeps them.
4. On Linux it is the portal `org.freedesktop.portal.ScreenCast` over the bus that gpuzi already has, and
   **PipeWire**, whose library is opened with `dlopen` the first time that a person chose something.
5. On a Mac it is the dialog of ScreenCaptureKit, opened in the same way, from macOS 14.

## Why

- **The desktop asks.** On Wayland there is no other way, and on a Mac this one needs no permission for the whole
  computer. So the app never has a list of the windows of a person, and gpuzi does not offer one.
- **PipeWire is a new dependency, but only of who uses this.** It is what every portal answers with, and its
  protocol is not one to write again: it shares memory and changes between versions. An app that never asks does
  not open it, and no build needs its headers. The parts of its interface that are used are written in Zig, and
  a test compares their sizes with those of its headers.
- **No thread.** Its loop has a descriptor, and the app waits for it together with its window, its timers and the
  bus. So a picture never arrives while a view is described, and nothing needs a lock.
- **A video.** The element, its corners and its fit are as with any other, and a change describes nothing again.

## Consequences

- The bus receives open files now. One that nobody takes is closed with the next message.
- On Linux the pictures come in memory that the processor reads, and are copied as those of any video. One of 4K
  is 33 MB, sixty times each second at most. A DMA-BUF would avoid it, and needs what ADR 0130 left for later.
- When several pictures arrived, only the newest one is shown.
- On a Mac a window that grows is still seen with the size that it had, made smaller to fit, and only one dialog
  is open at a time for the whole app.
- A recording of a session has the news and their sizes, without the pictures.
- A session of the portal is not kept: the person chooses again each time that the app opens.
- Each question to the portal has a name of its own. Without one all of them get the same, and the portal of
  Hyprland refuses the second.
- `portals.screens` has the conversation with a portal and a PipeWire that the check pretends to be. The real
  ones were tried by hand in a hidden Hyprland: a screen, a window that changes its size, a choice that is
  cancelled, and the end of the portal and of PipeWire while something is seen. On a Mac nobody has chosen
  anything in the real dialog yet.
