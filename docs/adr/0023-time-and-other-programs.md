# ADR 0023: timers, the time of day and other programs

Status: proposed, 2026-12-19. Evidence: the systems `queue` and `outside` of the simulator,
`src/runtime/outside_test.zig`, `tests/faults` and `examples/bar_check.zig`.
Closes: nothing.

D6 says that the clock and whatever comes from outside enter through one queue. This says how.

## Decision

1. **A timer is not an event.** The store has up to 64 of them, and each one is a `Handler` with a time. Each
   event of the queue brings the time at which it happened, and the timers that were due by then run before
   it. When nothing else comes, the window brings an event that says only that time has passed. So what runs,
   and in which order, depends on the events alone.
2. **The earliest timer goes first**, and of two at the same time, the one that was started first. A periodic
   timer that is late runs once and keeps its times. What a handler starts waits for the next event, also
   without a delay, so one event always ends.
3. **A timer whose entity is gone** is dropped when its time comes, once, and counted as any other handler
   (ADR 0012). One too many is an error for whoever starts it.
4. **The time of day is not a timer.** It comes from the clock of the system, when the minute changes, when
   somebody sets the clock and when the computer wakes up. It is already in the time zone of the user.
   Setting the clock while the alarm is being set is not an error: the alarm is set again, up to four times,
   and after that the next wait does not sleep and tries again.
5. **Another program is a channel.** An app has up to 4, and says at the start how long the longest line of
   each one is. The bytes are read into that room and arrive as whole lines, or as one answer when the other
   side closes. The event only points to them, so it stays below 64 bytes.
6. **Opening, sending and closing never fail.** A socket that is not there, that breaks or that the app closes
   is a channel that ends, and the end arrives through the queue, after the lines before it. It always
   arrives, and only once. Then the channel can be opened again.
7. **When the queue has no room, nobody reads.** The bytes wait in the other program, and nothing is lost.
   Lines have a quarter of the queue, so that another program never leaves the user without room. A line
   longer than its room is dropped, and the app hears `lost` in its place. Half a line or half an answer is
   never told.
8. **With a script nothing is opened.** The script says what would have come, and the app can be asked what it
   sent. The timers of a script run at their own time, so a test skips a whole day at once.

## Why not something else

- A timer as an event: 64 timers would need 64 places that are always free, and a late one would pile up in
  the queue or need a rule to merge.
- An error from opening a socket: what the app does next would depend on something that is not in the queue,
  and a recording could not repeat it.
- The bytes of the line inside the event: 48 of them fit, and titles are longer.
- Dropping lines when the queue is full, as input does (ADR 0013): a person cannot be asked to press a key
  again later, and a program can wait.
- A timer of the app for the minute: it measures how much time passes. After a night asleep it would show an
  old time, for up to a minute.

## Consequences

- An entity starts a timer with `context.timers()`, and reads a line with `context.told()`. Both are small
  additions to `core`, which still knows no clock and no sockets.
- An entity that opens channels keeps a pointer to them in its `data`.
- The time of the handlers is the one of the last event. After a long one it is a little old.
- Reading the time zone once a minute looks at one file, and the C library may reserve memory for it.
- A key that is held keeps a place in the queue (ADR 0013). With a very small queue and many keys held, the
  lines wait until one is released.
- Connecting does not wait, because a Unix socket answers at once. It would not be so for the network.

## Not decided here

- Other kinds of descriptors, and starting a program to read what it writes. Both can be channels.
- Work in another thread, which is also in D6. Its result can arrive as a message.
