# S3 + S8: incremental update with a transactional frame

Throwaway code. The conclusion lives in `docs/adr/0001-retained-tree-and-frame-transaction.md`.

```sh
zig test -lc src/simulator.zig
zig build-exe -lc -OReleaseSafe src/simulator.zig && ./simulator 1 1000
zig build-exe -lc -OReleaseFast src/benchmark.zig && taskset -c 3 ./benchmark
```

`results.txt` has three benchmark runs and the last simulator run.

Eleven faults were injected one at a time to check the simulator: skipped restacks (two), leaked
nodes, leaked blocks, undercounted nodes, undercounted blocks, commit before validate, a row colour
never written, a wrong glyph, an ignored width change and a row not moved. All were detected. The
colour fault escaped until the scene was also compared with the model, because a rebuild shares the
reconciler's code and repeats its mistakes.

Not covered: real shaping, a real flex engine, GPU upload, fragmented pools after long use, and
geometry checked by anything other than the rebuild.
