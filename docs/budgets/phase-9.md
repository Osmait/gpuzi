# Budget of phase 9: integration

Written on 2026-12-21, before building it. On closing the phase, the last column gets the measurements.

The load is the gallery of phase 6 in a window of 1280 x 800, with a screen reader that walks over all of
it, and the editor of notes with a file dragged onto it. Every limit belongs to `Limits`, so an app can ask
for less.

| Resource | How it is worked out | Estimate | Limit | Measured |
| --- | --- | --- | --- | --- |
| Role, name and state of an element | Nothing is kept: the views are described again when a reader asks (ADR 0051). What they say has a place for each of 1,024, 64 B or less | 64 KiB | 1,024 that say it in a window; the rest are left out of what is read | 56 B each: 56 KiB for 1,024, and only while they are asked for |
| D-Bus, a connection | A buffer to read and one to write, 64 KiB each. One for the session, and another for the bus of the screen readers, which is a different one | 256 KiB | A message that does not fit is refused, and the connection goes on | 88 KiB for the screen readers, in every app: 8 KiB to ask whether there is one, and 80 KiB to talk to it. 128 KiB more in an app that asks the desktop for something |
| D-Bus, at rest | A socket more in the wait of the loop, and none if the app asks for nothing of this | 0 wakes per second | 0 | 0. A quiet window wakes every 1.5 s with a bus and without one, both at the same moment: it fits with Hyprland asking whether it is alive |
| A screen reader, when there is none | One question at the start, whether one is on, and one signal if that changes | 0 per frame | 0 | 1 question, and 0 per frame |
| A screen reader, a question | It is answered from the frame that the user sees, without a copy of the tree | Below 0.05 ms | 0.5 ms, and 64 answers in one turn of the loop | 0.002 ms, and 0.018 ms the slowest of 37,000 |
| A screen reader, news | What has the focus, its value and its text, compared after a frame | 1 message for each change | 64 in one frame; more than that are one "all of it changed" | 0.001 ms to compare. There are never more than 16 |
| A dialog to open or save | One request that waits for its answer, and the paths that come back | 64 KiB | 1 for each window, 256 paths | 16 KiB for the paths of each window that the app may have |
| Light or dark | One question at the start and a signal when it changes | 1 event for each change | 0 at rest | 1 question and 1 event for each change |
| A notification | Its title, its body and its buttons, until it is answered or closed | 1 KiB | 16 that wait | Nothing of its text is kept: it is written straight into the message |
| Dragging between apps | The offer, its kinds and the paths, read as the clipboard does | 64 KiB | 1 drag at a time | 128 KiB: a room for what comes and another for what goes |
| A picture in the clipboard | It is read as a PNG into the room of the images, and written as one | The size of the picture | What `Limits` gives the images | Nothing unless the app asks for it, and then twice the limit: a room for what comes and another for what goes |
| Touch | A finger has where it started, where it is and what it holds: 32 B x 10 | 320 B | 10 fingers | One finger is followed, the first one (ADR 0055). The others are not heard |
| A finger that scrolls, CPU | As a step of the wheel, 0.27 ms in phase 7 | Below 0.3 ms | 1 ms | 0.09 ms in the middle case, as the wheel, without the graphics card. The slowest 1% is not known: the computer was busy with other work |
| Our memory after `init` | Nothing is reserved later | 0 B | 0 B | 0 B: the allocator of an app refuses everything after `init` |

- The plan said that elements have a role, a name and a state since phase 4. They do not: there is nothing
  of it in the code. It is the first piece of this phase, because the rest of the screen reader needs it.
- D-Bus is a socket and a format of messages. A client of our own needs no new dependency; one with
  `libdbus` would. It is decided in an ADR before its code.
- What is not known yet: how many questions Orca asks when a window opens, which Orca expects of a text that
  is edited, and whether what writes a PNG can be as small as what reads it. Each one is tried before the
  code that depends on it.
- To close the phase [G9.1], Orca has to be installed, and a person has to hear it.
