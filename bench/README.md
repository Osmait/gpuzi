# The app of the comparison

[gui-bench](https://github.com/zortax/gui-bench) draws the same app with several frameworks, uses it in a
compositor of its own and times the answers. `bench/dashboard.zig` is that app made with gpuzi.

What it looks like, its texts and its numbers are a translation to Zig of `apps/shared/dashboard.rs` and
`apps/shared/cli.rs`, at the commit `09e4a1f`. They are under the license Apache 2.0, as gpuzi is. The rest
was written for gpuzi and uses only its public interface.

```sh
zig build dashboard -- --scenario app --rows 100
zig build dashboard -- --scenario list --rows 3000
zig build dashboard-app      # leaves zig-out/bin/gpuzi-bench, always optimized
zig build check-dashboard    # its tests
```

## What it builds by hand

The bench marks what an app had to build by hand. This one was written on 2026-12-19, when gpuzi had none of these. It
has all of them now, and the app stays as it was, so that its numbers can be compared with the older ones:

- **Switches, checkboxes and the menu** are boxes with a click.
- **The turning square** is 25 circles that move.
- **The upper corners of the table** are round and the lower ones are not: a second box covers the lower ones.

## How it is made

Each card is a view, and so is each order. The mouse over an order paints that one again, and a click on a
filter describes only the table. An app for people would be written the same way.

## Running the comparison

1. Build the runner and the apps of gui-bench as its README says.
2. Copy `gpuzi-bench` to `apps/gpuzi/target/release/` in it.
3. Add gpuzi to the list in `runner/src/frameworks.rs`, with `app` and `name` as `gpuzi`.
4. Run it with a quiet computer:

```sh
runner/target/release/gui-bench --scenarios app,list --frameworks gpui-kit,gpuzi --rows 3000
```
