# ADR 0027: recordings

Status: accepted, 2026-12-19. Evidence: `src/runtime/recording_test.zig`.
Closes: nothing.

A mistake that a person finds in their app is hard to find again. Everything that an app hears comes through one
queue (D6), so writing that down is enough to do it again.

## Decision

1. **A recording is what the loop took from the queue**, turn by turn, and whether the frame of each turn was
   shown, lost or not drawn. `HeadlessApp.replay` gives each turn the same again, without a screen.
2. **It is turned on by hand**, with the room that it may take. When it is full it stops, and what came before
   is still good.
3. **It starts with a version, and any other is refused** (A8). A test keeps the digest of a recording with one
   of each thing, so the format cannot change by accident.
4. **Each thing is written byte by byte**, and not as it is in memory.
5. **It is read whole before it is used.** One that is cut or broken is refused with an error, and one that says
   strange things does what strange input does: nothing.
6. **What comes from the clipboard is never written** (K13). What the app copies in the same run can be pasted
   when it is done again, because the copy happens again too.
7. **A field can be private** (`Keys.is_private`). Each letter is written as an `x`, without its key, so the
   recording has the length of a password and nothing else.
8. **What an input method composes and writes is there too**, since version 2 (ADR 0028).

## Why

- With a recording before the queue, doing it again would depend on how the events were joined. After it, there
  is nothing left to decide.
- The frames matter: a click goes to what the user was looking at (A3), so a frame that arrives one turn later
  can change who gets it.
- Leaving private letters out whole would move the cursor to another place, and all that follows would be
  something else.

## Consequences

- The app has to start as it was, with the same data. A recording does not have the state of the app.
- **What other programs say is in it**, such as the titles of the windows that the bar gets. So is everything
  written in a field that is not private. Who sends a recording to somebody has to know it.
- It is in memory. An app that wants it after a crash has to write it to a file while it fails.
- There is no field yet that hides its letters on the screen. `is_private` is only about recordings.
