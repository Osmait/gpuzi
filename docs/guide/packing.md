# Giving an app to somebody

`add_bundle` makes of a program what a person installs. It is a function of the `build.zig` of gpuzi, so the
`build.zig` of an app imports it by the name that gpuzi has in its `build.zig.zon`:

<!-- from tests/external_consumer/build.zig -->
```zig
const gpuzi_build = @import("gpuzi");
```

Here `gpuzi` is the dependency, and `consumer` the program that `b.addExecutable` gave:

<!-- from tests/external_consumer/build.zig -->
```zig
    const step = b.step("bundle", "Make what a person installs");
    gpuzi_build.add_bundle(b, gpuzi, step, .{
        .program = consumer,
        .id = "org.example.counter",
        .name = "Counter",
        .version = "1.2.0",
        .icon = b.path("src/icon.png"),
        .links = &.{"counter"},
        .files = &.{.{ .name = "Count", .extension = "count", .mime = "text/plain" }},
    });
```

`zig build bundle` leaves in `zig-out`:

| For | What | How it is installed |
| --- | --- | --- |
| Linux | `counter-1.2.0` and `counter-1.2.0.tar.gz` | What is inside of the folder goes to `~/.local`, or to `/usr` |
| macOS | `counter.app` | It is dragged to Applications |

- `id` has to be the `app_id` of the window. By it a desktop knows which window is of which app, and shows its
  icon.
- `icon` is a square PNG of 128, 256 or 512 pixels on each side. The largest looks best on a Mac.
- `version` goes in the names of the files, and in what a Mac says of the app.
- A name with a line break, or an identifier with a space, stops the build and says why.

Compile it with `-Doptimize=safe`. A debug build is many times larger and slower.

## Links and files

With `links`, the system opens the app for `counter:anything`. With `files`, it is one of those that can open
a file of that kind. How they come to the app is in [outside.md](outside.md): on a Mac with `Ui.hear_links`,
and on Linux in the arguments of the program,
which `Ui.give_to_first` gives to the process that is open already.

On Linux, after copying the folder by hand, this tells the desktop about them:

```sh
update-desktop-database ~/.local/share/applications
```

## What it does not do yet

- **On a Mac it is signed only for the same Mac.** On another one, the system warns or does not open it. For
  that it needs an account of a developer of Apple, `codesign` with its certificate, and `notarytool`.
- A program for a Mac is packed on a Mac, whose system signs it.
- On Linux the libraries of the system are not in the package. The other computer needs the ones of
  [start.md](start.md), and a system at least as new as the one where the app was compiled.
- It makes no `.deb` and no AppImage.
