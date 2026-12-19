# Budget of phase 2: retained core

Written on 2026-12-18, before building it. On closing the phase, the last column gets the measurements.

The load is a list of 3,000 rows, each with a box, an icon and a label. Text does not exist yet, so a
label is a rectangle with a given size. That makes 3 nodes per row and about 9,000 in all. Every limit
belongs to `Limits`, so an app can ask for less.

| Resource | How it is worked out | Estimate | Limit | Measured |
| --- | --- | --- | --- | --- |
| Retained nodes | 16,384 × 200 B | 3.1 MiB | 4 MiB | |
| Elements described in one frame | All the nodes in the worst case, 16,384 × 128 B | 2 MiB | 4 MiB | |
| Shapes kept on our side | 8,192 × 64 B | 512 KiB | 512 KiB | |
| Event queue | 1,024 × 64 B | 64 KiB | 64 KiB | |
| Our memory after `init` | Nothing is reserved [G2.2] | 0 B | 0 B | |
| CPU, one row changes | S3 took 200 ns without real layout. Flex goes up to the first ancestor of fixed size | Below 10 µs | 1 ms | |
| CPU, all is described again | S3 took 495 µs for 3,000 rows without real layout, which may double it | Below 1.5 ms | 6.06 ms | |
| Cost of a row among 3,000 against one among 100 | S3 measured 1.1 times | Below 1.5 | 2 | |

## What could make this wrong

- The 200 B of a node come from the plan, not from a design. Flex keeps its inputs and its last results,
  and may need more.
- The layout of S3 was a sum of heights. A real one visits some nodes twice, to measure and to place.
- A list that is not virtualized moves all the rows below the one that grows. That cost follows the size
  of the list, and the plan accepts it until phase 4.
- 8,192 shapes do not hold 3,000 rows of 3. Only what is visible is painted, so the paint step has to
  discard the rest, and that needs a check of its own.
