# ADR 0072: a limit takes no memory until it is used

Status: accepted, 2026-12-22. Evidence: the test `ui: what nobody uses yet is reserved and not written`.
Closes: nothing.

## Decision

1. **Reserving is not writing.** Everything is still reserved at the start, but a pool writes in its memory only
   when somebody takes a place in it.
2. **A list of free places holds those that were given back.** One that nobody had comes from a count, and only
   when no other is left. The order is the same as before, so nothing changes in what an app shows.
3. **The table of keys is as large as twice the elements that there are,** and not twice the limit.

## Why

- Linux gives a page of memory when it is written. A pool that links all its places at the start takes all of
  its limit, also in an app that never comes close.
- The final table of S6 showed 149 MB where two days before there were 130. The sections of the texts (ADR 0067)
  had 144,512 places of 64 B, all linked at the start: 9 MB, for a window that uses few of them.
- The same was true of older lists: the elements of the layout, the painted shapes and the table of keys.

## Consequences

- The app of the table takes 17 MB less of its own memory, and the list of a million rows 1.6 MB less.
- What a window used once stays with it, also when it has less to show. Giving it back was tried before, and
  taking it again costs over a millisecond.
- An app can ask for limits with room to spare and pays only in addresses.
