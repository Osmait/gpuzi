Traces that failed once. `zig build ci` replays all of them, and all of them must pass.

When the simulator fails it leaves the shortest trace in `zig-out/failures`. Move it here, with a
name that says what was wrong, in the same commit as the fix.

`pool_stale_handle.zon` comes from a fault injected on purpose (`stale_handle_accepted`), so that
the format and the replay are always exercised.
