# ADR 0011: our own flex engine

Status: accepted, 2026-12-18. Evidence: the tests of `src/layout`, the simulated system `layout` and
the check `layout.taffy`.
Closes: D9.

## Decision

1. `src/layout` implements flexbox with the rules and the defaults of CSS, except that a box is a
   column unless it says otherwise, and its size includes the padding. It owns neither the tree nor
   the styles.
2. A `compute` goes over the tree in a fixed order: the widths that the content allows, the widths,
   the heights and the places. Each step is a loop over a queue. Nothing recurses.
3. `mark` only writes the node down. `compute` follows the change upwards and stops as soon as a box
   gives its parent the same answer as before. The path to the root is walked, but not laid out.
   `mark_style` is given the old style, because whoever replaces it has both. A copy of each one here
   would take 104 bytes, almost as much as all the rest that the engine keeps of a box.
4. Every remembered number is a function of the current styles. The result is therefore the same, bit
   for bit, as working everything out again.
5. All storage has a fixed number of items for each node, reserved in `init`.

## Why

- In CSS, widths do not depend on heights, except in a column that wraps. So one pass for each
  direction is enough, instead of asking each box several times with different limits and keeping
  the answers, as general engines do. Wrapping columns arrange their items a second time when they
  stretch them.
- ADR 0001 feared storage whose size is only known during layout. Lines were the candidate. One bit
  in the first item of each line replaces a list of lines.
- The size that a box wants is worked out only when its parent asks. Most boxes are stretched or have
  a size, and then a text inside them changes without anybody above noticing.
- A browser was the judge while writing it. It settled what the specification leaves open.

| Nodes looked at | 100 rows | 3,000 rows |
| --- | ---: | ---: |
| A text changes its width inside its row | 27 | 27 |
| A leaf is marked and nothing changed | 20 | 20 |
| A row in the middle becomes taller | 729 | 21,029 |
| Everything, the first time | 2,627 | 78,027 |

A node counts once for each step that reads it. The rows are in a list beside a sidebar, as in
`src/layout/tests.zig`.

## Consequences

- Not supported: reversed directions, `order`, baselines, proportions between width and height,
  percentages in margins and padding, and insets that move a box of the flow. The first three can be
  added without changing the design.
- Where it differs from newer browsers: between two insets, `align_self` does nothing. A shrinking
  wrapped column is as wide as its widest item, as in Firefox. Chrome makes it as wide as its lines,
  which needs the heights before the widths, against point 2. It is the only case of Taffy that
  runs and does not give the numbers of Chrome.
- Items that do not fit shrink, and then the content of each one matters to the rest. A long list
  belongs in a box with its natural height, or its rows should say `shrink = 0`. Otherwise a change
  in the content of one row reads all of them.
- What scrolls or clips should have a minimum of 0. Only then may it be smaller than its content.
- A row that changes its height moves the ones after it, so that work grows with the list.
- Text enters through `leaf_widths` and `leaf_height` of `src/layout/style.zig`.
- The flexbox cases of Taffy run in every change (K2), from `tests/taffy`. They are 2,848: each of
  712 fixtures in four variants, with what Chrome gave. 740 run. The other 2,108 use something that
  is not here, and `left_out.zon` has each name with its reason. More than half of them go from
  right to left.
- Chrome's numbers come rounded. Where some number was not whole, `exact.zon` has the one of
  Firefox, so that no difference can hide below half a pixel.
