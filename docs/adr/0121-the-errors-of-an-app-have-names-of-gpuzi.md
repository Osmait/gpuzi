# ADR 0121: the errors of an app have names of gpuzi

Status: accepted, 2026-12-24. Evidence: the tests of `src/runtime/app_errors.zig` and `src/runtime/runtime.zig`.

Closes: nothing.

## Decision

1. `App.init` gives `App.InitError` and `App.run` gives `App.RunError`: six names and five. They are the same on
   every system.
2. There is a name for each thing that an app would do in another way, and not for each cause.
3. The inner errors become one of them in a single place, `app_errors.zig`. When the name changes, the first one
   goes to the log as a warning.
4. A failure of the driver without a better name is `NoGraphics`. One of the start is `NoDesktop`.
5. Without `xdg_wm_base`, what floats over a bar is drawn inside of it. Before, it ended the app.

## Why

- **33 names came out of `App.run` on Linux**, such as `CompressionExhaustedEXT`, and nobody can do anything
  special with them. On a Mac it was `anyerror`, so a `switch` for both systems was not possible.
- **They came from `vulkan-zig`**, so a new version of it could change what apps compile against.
- **`WindowRefused` is not in what the issue proposed.** A bar tries again when its screen goes away while it
  opens, and with `NoDesktop` it could not tell that from a computer without a desktop.

## Consequences

- An app that names the old errors has to change them. `docs/migrating.md` has the list.
- An inner error that is new gets the name of point 4 without anybody noticing. The log says which one it was.
- `ImageApp` keeps the names of the driver: it is for tests and tools, and it is not part of this.
