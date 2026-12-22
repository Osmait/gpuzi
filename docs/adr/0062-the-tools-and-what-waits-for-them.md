# ADR 0062: four tools, and what has to be put right after them

Status: accepted, 2026-12-22. Evidence: none; it is a decision of the maintainer.
Closes: nothing.

## Decision

1. **Phase 11 has four tools, in this order:** the inspector [X1], the memory of each view [X2], loading the
   code again [X3] and going back in time [X4]. They were one line of the plan, and now each one has its check.
2. **What phase 10 left wrong waits for them, and has a code too.** It is the first work of phase 12: a line of
   many points that takes longer than its budget [V1], photos without round corners or smooth when they are
   larger [V2], the profiles of color of a photo [V3], and a long text that is slow to write in [V4].
3. **An app that does not use the tools pays nothing for them.** What they need is worked out when somebody
   asks, and is not in a build that did not ask for it.

## Why

- A list of defects in an answer is forgotten. A requirement that nothing proves keeps its phase open.
- The inspector goes first because the others show what they find in it: how much a view takes, what was loaded
  again, and how everything was at another moment.
- The maintainer chose to have the tools before putting the rest right. None of the four defects stops an app.

## Consequences

- ADR 0060 and ADR 0061 say which defects they leave. This one says when they are looked at.
- The criterion of the phase does not change: reproduce a failure, fix it and see the fix without losing the
  session [G11.1].
