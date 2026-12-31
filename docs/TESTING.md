# How gpuzi is tested

There are two speeds:

| Command | When | What |
| --- | --- | --- |
| `zig build check` | After each change | Format, style, unit tests, the interface, and 300 seeds of the simulator. About a minute |
| `zig build ci` | Before `main` | Everything on this page. Some twenty to forty minutes with nothing compiled before |

On GitHub seven computers share the second one: `-Dshard=none` leaves the faults out, and `-Dshard=2/6` tries
the second sixth of them ([ADR 0145](adr/0145-several-computers-share-the-checks.md)).

## An error leaves something behind

`tests/bugs.zon` has each error that was fixed since 0.8.0, with what would notice it now (ADR 0144):

```zig
.{
    .issue = 12,
    .what = "What the person who used it saw",
    .class = .limit,
    .checks = .{"test.runtime.menus: a submenu deeper than the popups of a window stays closed"},
    .elsewhere = "Where else the same mistake was looked for, and what was found",
    .general = .{ .check = "controls.menu" },
},
```

`.general` is the check that would find another error like this one, which is never a unit test: those only know
the case that they were written for (ADR 0146). When there can be none it is `.{ .none = "why" }`.

`zig build ci` fails when one of those checks did not run, and when the message of a commit says that it fixes an
issue without an entry: `Fixes: #12, #13`. What turned out to be no error goes in `.no_errors`, with why.

A test of Windows or of a Mac is named as `windows_test.NAME` or `mac_test.NAME`. It cannot run on Linux, so `ci`
only looks for its name in the files of that system, and says how many errors have nothing else. Those tests run
with `zig build windows-test -Dwindows` on Windows, or on Linux with `-fwine` too, and with `zig build test` on a Mac.

The class says where errors come from: `combination`, `misuse`, `platform`, `limit`, `speed`,
`logic` or `missing`. The one that grows is where a check of its own is worth writing.

## What nobody may delete

`PLAN.md` gives a code to each rule and criterion. `plan/requirements.zon` says how each one is verified.
`zig build ci` runs every check and then compares three things: the plan, that file, and what really ran.
Each check writes the names of what passed to a file, its ledger, and the verifier believes only ledgers.

| Kind | Meaning | Who decides |
| --- | --- | --- |
| `automatic` | Named checks that ran in this build | The machine |
| `measured` | Raw samples in `evidence/`, compared here with the limit | The machine, about numbers a person recorded |
| `recorded` | A decision record lists it under `Closes:` | A person |
| `attested` | Somebody states in `evidence/` what they saw | A person |
| `review` | Only judgment can tell | A person, in every change |

The last three are not proofs. The tool makes sure that somebody signed, and that nothing was forgotten. It
cannot tell whether the text reads well or the bar looks right.

The build fails for a code in the plan that nobody verifies, a verification for a code that is not there, a
check that was named and did not run, a criterion whose words changed without its `.lock`, or a measurement
outside the protocol or over its limit.

What a person still has to measure or see does not stop the build. `zig build release` lists it, and also
the evidence that is of older code, and fails until there is none: that is 1.0.

## The checks

| Step of the build | What it proves |
| --- | --- |
| Unit tests, in debug and safe modes | Limits: empty, exactly full, one too many. A leak is a failure |
| Unit tests, in fast and small modes | What the compiler does with an app that is given to people breaks none of them. Not small mode on ARM, where this Zig makes a mistake of its own |
| Layers | 15 forbidden imports do not compile, and the allowed ones do |
| Code of the Mac | It compiles for a Mac on any computer, with its tests and the programs that use its windows. Nothing is linked, so it needs nothing of Apple. It does not see a wrong selector, nor a wrong type in `send`: only a Mac does |
| Panics | Breaking a rule ends the program, also in fast and small modes |
| Compile errors | Wrong uses that the compiler can see do not compile, and the error names them |
| Simulation | 10,000 seeds of 1,000 events of each system, in four processes, against an independent model |
| Whole apps | The gallery, the notes, the chat and an app with every kind of control and window, used at random by somebody who presses anything: 400 seeds each. Nothing stops them, they rest when nobody touches them, they look as if every view were described again, and a screen reader can read all of it |
| Hardly any room | The same person uses the same apps, 200 seeds each, with limits near what they took or below. Until something is refused both show the same. After that the app goes on and rests |
| Growth | What each key, each use of the mouse and each kind of file costs with eight times the content, in instructions. What touches what is seen may not cost more, and nothing grows faster than the content |
| Models of the controls | An area, a select, a slider and a tree of menus, used at random by hand and by the app, do as a plain model of each one |
| Windows | One script of what happens to three windows, said as each system says it (Wayland, X11, a Mac, Windows), also when it comes late. The app hears the same in all of them |
| Drawings | 780 small SVG files look as Firefox, resvg and librsvg draw them, within 12 of 255 in each 8 by 8 pixels. What gpuzi refuses is written there |
| Misuse | 300 apps that say absurd values in every part of the interface: numbers that are none, bytes that are no text, lists without anything. A frame may be refused. The app goes on, and the next right view looks right |
| Limits | The instructions of twelve steps in the app of gui-bench and of changing one row of 3,000, within 10%, and the memory that it asks for, within 2%. Less is also a failure, until the file says so. Where nobody counts instructions, only the memory is compared, and it says so |
| Same in both modes | Debug and safe builds observe exactly the same, in the simulator and in whole apps |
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

## Whole apps and absurd values

```sh
zig build whole-app -- --app mixed --seed 1 --seeds 100
zig build misuse -- --seed 1 --seeds 100
```

A failure prints the words that repeat it. A new control or a new kind of window goes in
`tests/whole_app/mixed.zig`, which also demands that somebody got to it. A new part of the interface goes in
`tests/misuse/misuse.zig`.

With `--room tight` the apps have hardly any room. A new limit of a window is chosen there by its name, and one
that nobody can count from outside needs a guess in `tests/whole_app/tight.zig`.

## What grows, and the models of the controls

```sh
zig build growth -- --only "at the end"
zig build text_area -- --seed 1 --seeds 100
zig build controls -- --only slider --seed 1 --seeds 100
```

A new action of an area goes to `tests/growth/writing.zig` and to the model in `tests/text_area`. A new control
that keeps something has a model of its own in `tests/controls`.

## What things cost

`zig build limits` compares, and `zig build limits -- --write tests/limits.zon` keeps the new numbers. They
are instructions and bytes, and not times, so they are the same on a busy computer. What they cannot tell,
such as the graphics card and waiting for memory, is measured by hand before a version (`docs/BENCHMARKS.md`).

## Mistakes that nobody notices

`zig build mutants -- layout --since origin/main` puts one small mistake at a time in a copy of the lines that
changed, such as `<` for `<=`, and says which ones the tests of that module do not notice. Without `--since` it is any
line of it. It stops after five minutes, or after `--seconds`.

It is for whoever writes a change, and no check depends on it: some mistakes change nothing that anybody could see,
and others are noticed by the simulator or by the whole apps, which it does not run. Look at each one, and write the
test that is missing or take away the code that does nothing.

## A new system for the simulator

To simulate something new, write a system like `src/simulator/pool_system.zig` and add it to
`systems`. Its model must not share code with what it checks.

## Comparing with other frameworks

It is not a check: the numbers depend on the computer. `docs/BENCHMARKS.md` has the table, who wrote
each app, and how to measure it again.

## Evidence

One file per requirement, `evidence/<code>.zon`. `zig build source-digest` gives the digest, which ties the
evidence to the code. When the code changes the build goes on, and `zig build release` asks for it again.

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
