# ADR 0010: public with the first alpha

Status: accepted, 2026-12-18, and changed by ADR 0019. Evidence: none; it is a decision of the
maintainer.
Closes: O2.

## Decision

1. The name is gpuzi and the license is Apache 2.0 (ADR 0009).
2. The repository becomes public on closing phase 3, which releases 0.1-alpha. Until then it is private.
3. The criterion that asked for it in phase 1, G1.6, becomes G3.3 and asks for the same.

## Why

Phase 1 can only draw rectangles. The alpha is the first version that somebody else could use.

## Consequences

- The alpha cannot be closed with a private repository.
- Opinions from outside arrive later, when changing the design costs more.
- GitHub charges minutes to the account while the repository is private, so commits are pushed in groups.
