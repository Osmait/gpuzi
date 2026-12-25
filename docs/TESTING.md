# How the plan is verified

`PLAN.md` gives a code to each rule and criterion. `plan/requirements.zon` says how each one is
verified. `zig build ci` runs every check and then compares three things: the plan, that file, and
what really ran.

Each check writes the names of what passed to a file, its ledger. The verifier believes only
ledgers. A requirement whose check did not run fails the build.

## Ways to verify

| Kind | Meaning | Who decides |
| --- | --- | --- |
| `automatic` | Named checks that ran in this build | The machine |
| `pending` | The check does not exist yet. Its name is reserved, with the phase that needs it | The machine, later |
| `measured` | Raw samples in `evidence/`, compared here with the limit | The machine, about numbers a person recorded |
| `recorded` | A decision record lists it under `Closes:` | A person |
| `attested` | Somebody states in `evidence/` what they saw | A person |
| `review` | Only judgment can tell | A person, in every change |

The last three are not proofs. The tool makes sure that somebody signed, that the signature is about
the current code, and that nothing was forgotten. It cannot tell whether the text reads well or the
bar looks right.

## What makes the build fail

- A code in the plan that nobody verifies, or a verification for a code that is not there.
- A check that was named and did not run, or a pending one that already runs.
- Something due in a phase that has ended.
- An acceptance criterion whose words changed without its `.lock`.
- A ✔ in the plan without the work behind it.
- A layer before its phase, a phase without its estimate in `docs/budgets`, or a closed one without its
  page in `docs/phases`.
- A measurement outside the protocol or over its limit.

`zig build gate` also fails while the current phase has something missing, and lists it. To close a
phase: make `gate` pass, write the page that explains it and the estimate of the next one, and raise
`phase_current`.

## The checks

| Step of the build | What it proves |
| --- | --- |
| Unit tests, in debug and safe modes | Limits: empty, exactly full, one too many. A leak is a failure |
| Layers | 15 forbidden imports do not compile, and the allowed ones do |
| Code of the Mac | It compiles for a Mac on any computer, with its tests and the programs that use its windows. Nothing is linked, so it needs nothing of Apple. It does not see a wrong selector, nor a wrong type in `send`: only a Mac does |
| Panics | Breaking a rule ends the program, also in fast and small modes |
| Compile errors | Wrong uses that the compiler can see do not compile, and the error names them |
| Simulation | 10,000 seeds of 1,000 events of each system, in four processes, against an independent model |
| Same in both modes | Debug and safe builds observe exactly the same |
| Faults | Broken copies of the code are caught, each in the expected way |
| Regressions | Every trace that failed once passes now |
| Failures | A whole app runs against a fake driver and a fake compositor. Each call and each allocation fails once; the error must arrive and no object may stay. A lost device is the exception: the app recovers, and the error arrives only when it keeps happening |
| Keyboards | Strokes, accents and AltGr with the real layouts us, es, de, latam and ru. They come from the `xkb-data` of the computer, and the accents from `libx11-data`. Without them the check fails and says so |
| Reference images | Every case looks as it should in a software driver, within 2 of 255 per channel. Three of them are windows with text, from the description of a view, with the fonts of `tests/fonts`. Two frames at a time share an atlas whose glyphs come and go. The validation layer stays silent, also about what does not wait for something else, after proving that it listens |
| Cases of Taffy | Hundreds of small trees get the same boxes as in a browser, also after changing each box and back. What the engine does not have is listed by name |
| Rules of Unicode | All 889,335 cases that Unicode publishes for directions, lines, graphemes, words and emoji. The tables are made again and must come out equal |
| Examples | The bar runs without a desktop. A script says what Hyprland and the user do, good and bad, twice, and both runs show the same |
| External project | Somebody else builds a counter with only the published files and a font of their own. A script presses its button, and the number has to change |

## The simulator

```sh
zig build simulate -- run --seed 1 --seeds 1000 --events 1000
```

Each batch runs in its own process, so a panic is also a result. A failure prints its seed and
commit, and leaves a trace in `zig-out/failures` from which no event can be removed without losing
the failure. It may not be the shortest of all. Move it to `tests/regressions` with the fix.

A run also fails when it never reaches one of the situations that its system lists, such as a full
pool: a test that does not get there proves nothing.

A hang is not detected; it ends with the time limit of CI.

To simulate something new, write a system like `src/simulator/pool_system.zig` and add it to
`systems`. Its model must not share code with what it checks.

## Comparing with other frameworks

It is not a check: the numbers depend on the computer. `docs/BENCHMARKS.md` has the table, who wrote
each app, and how to measure it again.

## Evidence

One file per requirement, `evidence/<code>.zon`. `zig build source-digest` gives the digest, which
ties the evidence to the code: if the code changes before the phase closes, repeat it.

```zig
.{
    .commit = "<40 digits>",
    .source_digest = "<from zig build source-digest>",
    .date = "2027-01-31",
    .claim = .{ .attested = .{ .by = "...", .statement = "What was seen, and where." } },
}
```

A measurement uses `.measured` with the fields of `Measurement` in `tools/registry.zig`. The protocol
is fixed: fast mode, at least 5 runs, 5 s of warm-up, 30 s of capture and 1,000 samples per run. The
worst run decides.
