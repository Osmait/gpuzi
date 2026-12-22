# ADR 0068: the points of a line that are nearly in line are joined

Status: accepted, 2026-12-22. Evidence: the check `measure.a_long_line` and the simulation of strips.
Closes: nothing.

## Decision

1. **While a line is made wide, the points that are nearly in line with each other are one straight piece.**
   What it leaves out is never farther than half of the tolerance that curves are cut with.
2. **It remembers no points:** only between which angles the next one may be.
3. **Fills and lines with dashes keep every point.**

## Why

- A chart of 4,096 points in 1,280 pixels has three for each pixel. Each one made a joint that nobody could see,
  and the first drawing took 0.69 ms. Now it takes 0.16 ms.
- In a fill, two shapes that share a side would leave a line between them if each one left out other points.
  The simulator found it.

## Consequences

- A line that is all noise has nothing to join: with half a pixel it takes 2.5 ms the first time, and with
  twenty pixels 6.4 ms. An app with such a chart does better by joining its points before.
