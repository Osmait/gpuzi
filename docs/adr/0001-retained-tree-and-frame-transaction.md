# ADR 0001: retained tree and frame transaction

Status: proposed, 2026-12-18. Evidence: `s3_s8_update` in the `phase-0` branch.
Closes: S3, S8, D1, D2, D10.

## Decision

1. Nodes keep a stable slot in a pool and are linked by `u32` index: parent, first child, next and
   previous sibling. Positions are relative to the parent.
2. A change marks its view. Only marked views are described and reconciled again.
3. Primitives live in fixed blocks owned by one view, in that view's coordinates.
4. A frame is `prepare`, `validate`, `commit`. The first two may fail and change nothing visible.
   `commit` returns `void`.
5. `commit` frees before it allocates. `validate` replays the same slot traffic in the same order,
   through the same reconciliation code, so the two cannot disagree.

## Why

The acceptance criterion was set before measuring: with the transaction active, changing one row of
3,000 may cost at most twice what it costs with 100 rows.

| Update, p50 | 100 rows | 3,000 rows | 10,000 rows |
| --- | ---: | ---: | ---: |
| Change a colour | 180 ns | 200 ns | 210 ns |
| Change text, same size | 180 ns | 200 ns | 210 ns |
| Scroll a virtual list, 40 rows visible | 430 ns | 430 ns | 430 ns |
| Insert first | 0.73 µs | 16 µs | 53 µs |
| Change the column width | 4.9 µs | 161 µs | 541 µs |
| Rebuild everything | 15 µs | 495 µs | 1.65 ms |

The ratio is 1.11 at p50 and at most 1.43 at p99. Signals per field are not needed for this.

Inserting or moving a row is linear in the number of listed rows: the list is described again and
every later sibling moves. It writes no primitives except the new row's. Virtual lists avoid it.

In 2.4 million random steps with undersized pools, a refused frame never changed the published scene
and the pools always matched what was reachable.

## What the experiment changed

- `validate` first ignored the slots a frame was about to free. It refused frames that would have fit
  in 89% of capacity refusals, which would have blocked scrolling in a nearly full pool. Counting
  them brought that to 3%. The rest comes from the order in which views are processed.
- Comparing with a rebuild is not enough. An independent check against the model is also required.

## Alternatives not built

Double buffering, copy on write and an undo log. Counting first passed, so they were not needed.

## Revisit if

- Real shaping makes `prepare` dominate the frame.
- A real flex engine needs storage whose size is only known during layout, which `commit` forbids.
- Pools fragmented by long use change the ratio.
