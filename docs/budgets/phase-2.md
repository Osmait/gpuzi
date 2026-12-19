# Budget of phase 2: retained core

Written on 2026-12-18, before building it. On closing the phase, the last column gets the measurements.

The load is a list of 3,000 rows, each with a box, an icon and a label. Text does not exist yet, so a
label is a rectangle with a given size. That makes 3 nodes per row and about 9,000 in all. Every limit
belongs to `Limits`, so an app can ask for less.

| Resource | How it is worked out | Estimate | Limit | Measured |
| --- | --- | --- | --- | --- |
| Retained nodes | 16,384 × 200 B | 3.1 MiB | 6 MiB, was 4 | 5.2 MiB |
| Elements described in one frame | All the nodes in the worst case, 16,384 × 128 B | 2 MiB | 6 MiB, was 4 | 4.4 MiB |
| Shapes kept on our side | 8,192 × 64 B | 512 KiB | 512 KiB | 512 KiB |
| Event queue | 1,024 × 64 B | 64 KiB | 64 KiB | 40 KiB |
| Our memory after `init` | Nothing is reserved [G2.2] | 0 B | 0 B | 0 B |
| CPU, one row changes | S3 took 200 ns without real layout. Flex goes up to the first ancestor of fixed size | Below 10 µs | 1 ms | 0.0004 ms |
| CPU, all is described again | S3 took 495 µs for 3,000 rows without real layout, which may double it | Below 1.5 ms | 6.06 ms | 1.28 ms |
| Cost of a row among 3,000 against one among 100 | S3 measured 1.1 times | Below 1.5 | 2 | 1.1 |

The times are the p99 of `zig build measure-rows`, on 2026-12-19, on a computer that was also doing other
work. They go from the change to a scene ready to draw. Here every row is a view of its own, which makes 4
nodes per row and 12,001 in all.

| What changes | 100 rows, p50 | 3,000 rows, p50 | 3,000 rows, p99 |
| --- | --- | --- | --- |
| The color of an icon | 0.36 µs | 0.38 µs | 0.43 µs |
| The width of a label | 0.66 µs | 0.71 µs | 1.30 µs |
| Every row | 28 µs | 865 µs | 1,283 µs |
| Nothing | 0.02 µs | 0.05 µs | 0.05 µs |

## What the measurements say

- **Two rows passed their first limit, of 4 MiB.** It came from a guess of 200 bytes for a node, and the
  style alone takes 152. On 2026-12-19 the maintainer agreed to 6 MiB. Before that, a node went from 532
  bytes to 332, by not keeping styles twice and by packing them. ADR 0014 has the detail.
- The budget did not foresee the copies of the hit areas, which take 1.5 MiB. A whole window reserves 14.8
  MiB with the default limits, without the GPU.
- Nothing here was drawn. How long the GPU takes was measured in phase 1.

## What could make this wrong

- The 200 B of a node come from the plan, not from a design. Flex keeps its inputs and its last results,
  and may need more.
- The layout of S3 was a sum of heights. A real one visits some nodes twice, to measure and to place.
- A list that is not virtualized moves all the rows below the one that grows. That cost follows the size
  of the list, and the plan accepts it until phase 4.
- 8,192 shapes do not hold 3,000 rows of 3. Only what is visible is painted, so the paint step has to
  discard the rest, and that needs a check of its own.
