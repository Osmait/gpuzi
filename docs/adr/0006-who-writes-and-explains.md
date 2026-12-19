# ADR 0006: the assistant writes the code and explains each phase

Status: accepted, 2026-12-18. Evidence: none; it is a decision of the maintainer.
Closes: O1.

## Decision

1. The coding assistant writes all the code of the framework, in small commits.
2. The maintainer decides scope, name, license and publication, and judges what no tool can.
3. Closing a phase includes a page that explains it: what it is, what it is for, an example to play with
   from start to end, and only then the details. Its source is `docs/phases/phase-N.html`.

## Why

The maintainer wants to understand the project without writing it. Code that only its author understands
cannot be judged, so the explanation is part of the work and not an extra.

## Consequences

- The build fails if a closed phase has no page.
- Nobody has checked yet that a page explains well. The maintainer says so after reading it.
- The reviewer is also the only person who can say that the text looks right or that the bar is used
  daily. The assistant never writes that evidence on its own.
