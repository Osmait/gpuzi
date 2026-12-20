# S6: gpuzi beside other frameworks

What `docs/BENCHMARKS.md` on `main` needs to be measured again. It is throwaway code, as everything in
this branch.

## What is here

| Path | What it is |
| --- | --- |
| `apps/dvui`, `apps/gooey` | The app of gui-bench made with dvui and with gooey. **Written by the author of gpuzi**, not by those of gui-bench, dvui or gooey |
| `gui-bench.patch` | Adds gpuzi, zui, dvui and gooey to `runner/src/frameworks.rs`, with what each app built by hand |
| `run.sh` | Rounds in turns, each pass only with a quiet computer |
| `table.py` | The median over the rounds, one column per framework |

`data.zig` of both apps is a copy of `bench/dashboard_data.zig`, and `color.zig` is the color it needs.

## Versions

| Project | Commit |
| --- | --- |
| [gui-bench](https://github.com/zortax/gui-bench) | `09e4a1f` |
| [zui](https://github.com/bintis/zui) | `18a67d7`, its app is `Benchmark/` in that repository |
| [dvui](https://github.com/david-vanderson/dvui) | `4d64edb` |
| [gooey](https://github.com/duanebester/gooey) | `ae74dab` |
| GPUI | the `gpui-kit` app of gui-bench, plain and `tuned` |

## Steps

1. Clone gui-bench, dvui, gooey and zui side by side, at those commits. Apply `gui-bench.patch` to
   gui-bench and build its runner as its README says.
2. Copy `apps/dvui` and `apps/gooey` to `apps/` of gui-bench. Their `build.zig.zon` looks for the
   framework three folders up.
3. Build each app with `zig build -Doptimize=ReleaseFast` and copy the binary to
   `apps/NAME/target/release/NAME-bench`. For zui, `Benchmark/build.sh` leaves it in
   `Benchmark/target/release`. For gpuzi, `zig build dashboard-app` in its repository.
4. Set the CPU governor to `performance`, or the bench says that its reports are not valid. Measure
   with nothing else running. The repeats of the bench stay even: a hover goes in and out, and an
   odd count leaves the next step waiting for a change that never comes.

```sh
./run.sh ~/gui-bench final 3 gpuzi zui dvui gooey gpui-kit gpui-kit-tuned
python3 table.py app 3000 ~/gui-bench/results/final:gpuzi ~/gui-bench/results/final:zui ...
python3 table.py list 1000000 ~/gui-bench/results/final:gpuzi ...
```
