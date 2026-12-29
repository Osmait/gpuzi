# ADR 0004: one pipeline with small instances in GPU memory

Status: proposed, 2026-12-18. Evidence: `s2_pipeline` in the `phase-0` branch.
Closes: S2, D4.

ADR 0152 changes point 3: the memory is of the computer.

## Decision

1. One pipeline draws every primitive. Each instance carries its `kind`, and the fragment shader
   branches on it. Paint order is the order of the instances.
2. An instance takes 64 bytes. Fields that no kind uses at the same time share their place.
3. Instances are written straight into GPU memory that the CPU can map. Where there is none, they go
   to the memory of the machine.

## Why

The rule was fixed before measuring: one pipeline wins unless the best split is more than 0.30 ms faster
at p99, in CPU or GPU. With 33,000 instances of 96 bytes in the memory of the machine it lost by 0.35 to
0.37 ms on the GPU. The time went into reading instances over PCIe, not into the branch. With 64 bytes in
GPU memory it is at most 0.04 ms slower on the GPU and 0.23 ms on the CPU, over three runs.

One pipeline per primitive in paint order needs 6,000 changes of pipeline and 1.7 ms of CPU. Grouping by
kind avoids them, but only where nothing overlaps, and somebody has to prove that.

## Consequences

- A new primitive has to fit in 64 bytes, or keep the rest in another buffer.
- Writing to GPU memory costs the CPU about three times as much as to its own, so only what changed is
  written. Never read from that memory.
- Without mappable GPU memory one run lost by 0.31 ms. That case is slower, and accepted.
- Only one GPU was tried, with two kinds of primitive. Measure again when images and paths arrive.
