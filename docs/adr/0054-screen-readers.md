# ADR 0054: how a screen reader reads and uses an app

Status: accepted, 2026-12-21. Evidence: `accessibility.gallery`, the system `queue` of the simulator, and the
gallery and the example of windows read with `libatspi` 2.62.2 in a session of their own.
Closes: nothing.

## Decision

1. **Every app can be read, without asking for it.** `Sources.Options.voice` is on. An app that must not be
   read makes it null.
2. **Until somebody reads, there is one question.** The app asks the desktop once whether a reader is on, and
   is told if that changes. Only then does it connect to the bus of the readers, AT-SPI. When the last reader
   ends, it leaves.
3. **What is asked is answered from the frame that was laid out last**, written straight into the message.
   There is no second tree, and nothing is kept of any answer. If something is about to change, the window is
   laid out first.
4. **A turn of the loop answers at most 64 questions.** The rest wait for the next one, and so does who asks
   without taking the answers.
5. **News is told of one place only**: where the focus is, or the option of a list that the arrows are at. The
   state `transient` on everything tells the client not to remember the rest.
6. **What a reader does in place of the person goes through the event queue**: a click, the focus, the caret
   and a selection. So it is in one order with the keys and the mouse, and a recording has it.
7. **Places are of the window.** A question about the screen is refused, because Wayland does not say where a
   window is.
8. **What is written in a field for secrets is never told**, nor how long it is.

## Why

- Most people never start a reader. They should not pay for one, in memory or in wakes.
- A copy of the tree has to be kept equal to the tree. That is where other libraries have their errors, and
  what makes them slow when a list is long. Our frame has everything already.
- Asking is cheap: an answer takes 0.002 ms and the slowest one took 0.018 ms, so nothing has to be saved.
- A reader hardly speaks of what changes away from the focus. To tell it would be a message for each number
  that moves on a dashboard, and the reader throws them away.
- Orca and `libatspi` were read to learn what they expect. No code of theirs is here: their licenses are not
  ours.

## Consequences

- What changes away from the focus is not said aloud by itself. A region that announces its changes, as a
  message that appears for a moment, needs a role of its own, and there is none yet.
- A reader can press, choose and move the caret. It cannot set the number of a slider or write a text: for
  that it gives the focus, and the person uses the keys.
- The offsets of a text are in letters, and ours in bytes. Each question about one goes through the text up to
  there, which in a long note is the slow part of the answer.
- An answer has 64 KiB. So the children of one element are told all at once up to nine hundred of them, and
  a text as long as that. Above it the reader gets `LimitsExceeded`, and has to ask for the children one by one
  with `GetChildAtIndex`, or for a part of the text. A long list written with `open_rows` never gets there:
  only the rows in sight exist. Room for the largest answer that the limits of an app allow would be more
  than a megabyte in every app, for windows that nobody reads whole.
- A text of more than 16 KiB tells where the caret is, and not which letters changed.
- If `AT_SPI_BUS_ADDRESS` is set, that is the bus of the readers. When nobody can say whether there is a
  reader, as in a session that is only for a program, the app connects to it at once.
- The recordings have another version.
