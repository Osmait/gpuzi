# ADR 0052: our own client of D-Bus

Status: accepted, 2026-12-21. Evidence: the system `bus` of the simulator and the tests of `bus` in
`platform`.
Closes: nothing.

## Decision

1. **`platform.Bus` is a client of D-Bus in Zig**, without `libdbus` nor any other new dependency. It speaks
   over a socket of this computer, says who the user is, and sends and hears messages.
2. **It never waits.** What is sent stays in a buffer until the socket takes it, and what arrives is given one
   message at a time from the loop of the app. The greeting and the first calls leave together.
3. **Both buffers have a fixed size**, 64 KiB each. A message that does not fit is not sent, and the caller
   knows. One that arrives and does not fit is heard without its values, and the connection goes on.
4. **Every byte of a message is looked at before anybody reads it**: its types, its sizes, its padding and its
   texts, without recursion. After that a reader can only find another type than the one it expected.
5. **No descriptors.** We do not say that we can take them, so nobody sends them.
6. **Without a bus the app is the same**, minus what the desktop would have given.

## Why

- Screen readers, dialogs of files, the light or dark preference and notifications are all on D-Bus. It is
  the only door to them.
- `libdbus` asks for memory whenever it likes and has its own idea of a loop. `sd-bus` is a part of systemd,
  which not every desktop has. What we need of the protocol is a format and a greeting.
- The bus checks who sends, but not that a program sends what it promised. A value that is not what it says is
  the most likely mistake, so it cannot be more than an error.

## Consequences

- The simulator writes messages with an encoder of its own, in both orders of bytes. They arrive in pieces of
  any size, and some of them spoiled.
- A value longer than 64 KiB, such as a picture, cannot be read. Nothing of phase 9 needs one: files and
  pictures travel by their paths or through Wayland.
- There is no table of calls that wait. `send` gives a serial, and whoever asked compares it with `reply_to`.
