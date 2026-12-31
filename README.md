# gpuzi

A native UI framework for Zig, drawn by the graphics card. In the manner of [GPUI](https://www.gpui.rs/): the
state lives in entities, the views are written in code, and only what changed is described again.

![A notes editor made with gpuzi, with an open menu, a list and styled text](tests/golden/notes.png)

*`examples/notes.zig`. This picture is one of the tests: the build fails when gpuzi draws it in another way.*

## Status

**0.9.0, before 1.0.** The features are there, and it is young: few apps use it, and nearly all of them are by
its author. A new version may break something, and [docs/migrating.md](docs/migrating.md) then says what to
change.

| System | State |
| --- | --- |
| Linux with Wayland | The one that gpuzi is made for |
| Linux with X11, macOS | Being tried. They work, and fewer people and fewer desktops have tried them |
| Windows | Being tried. It has only run in wine |

## What it has

- **Layout and text.** Rows, columns and grids. Text in any script, also from right to left, with parts of
  different looks, that can be selected and copied. The boxes themselves go only from left to right.
- **Controls.** Text fields and areas with undo and input methods, buttons, check boxes, switches, sliders,
  lists to choose from, menus, dialogs and tooltips. All of them work with the keyboard and with a screen
  reader.
- **Content.** Lists of any length with rows of any height, photos, videos, SVG, and drawings of your own.
- **The desktop.** Several windows, popups, bars, file dialogs, notifications, the tray, touch, and dragging
  files and pictures from one program to another.
- **Tools.** An inspector that says which line made each box, code that loads again in an open window, going
  back in time, and tests that use an app without a screen.

## A first app

<!-- from examples/guide/first.zig -->
```zig
const std = @import("std");
const gpuzi = @import("gpuzi");

const theme: gpuzi.Theme = .{};

const Counter = struct {
    const Context = gpuzi.Context(Counter);

    state: struct { count: u32 = 0 } = .{},

    pub fn press(counter: *Counter, context: *Context) void {
        counter.state.count += 1;
        context.notify();
    }

    pub fn describe(
        counter: *const Counter,
        context: *const Context,
        builder: *gpuzi.Builder,
    ) !void {
        var room: [32]u8 = undefined;
        const said = std.fmt.bufPrint(&room, "Pressed {d} times", .{
            counter.state.count,
        }) catch unreachable;
        try builder.open(.{ .style = .{ .padding = .all(24), .gap = 12, .align_items = .start } });
        try builder.leaf(.{ .text = .{ .bytes = said, .style = theme.text } });
        try builder.leaf(.{
            .key = 1,
            .style = .{ .padding = theme.padding },
            .fill = theme.surface,
            .hovered_fill = theme.hovered,
            .radius = theme.radius,
            .on_click = context.on(.press),
            .text = .{ .bytes = "Press me", .style = theme.text },
        });
        builder.close();
    }
};

pub fn main(init: std.process.Init) !void {
    var ui: gpuzi.Ui = try .init(init.gpa, .{ .entities = &.{.of(Counter, 1)} });
    defer ui.deinit(init.gpa);
    ui.show(try ui.create(Counter, .{}));

    var app: gpuzi.App = undefined;
    try app.init(init.gpa, .{ .title = "Counter", .app_id = "org.example.counter" }, ui.view());
    defer app.deinit();
    try app.run();
}
```

A handler changes the state and says so with `context.notify()`. Only that view is described again.

## Use it

You need **Zig 0.17.1** and the development files of a few libraries. In Ubuntu 24.04:

```sh
sudo apt-get install glslc libvulkan-dev libwayland-dev wayland-protocols \
  libxkbcommon-dev libharfbuzz-dev libfreetype-dev libfontconfig-dev
```

On a Mac, the command line tools of Xcode and these:

```sh
brew install freetype harfbuzz pkgconf
```

In the folder of your project:

```sh
zig fetch --save git+https://github.com/Osmait/gpuzi
```

and in its `build.zig`:

```
const gpuzi = b.dependency("gpuzi", .{ .target = target, .optimize = optimize });
app.root_module.addImport("gpuzi", gpuzi.module("gpuzi"));
```

To open a window on Linux you need a driver of Vulkan 1.3. [The guide](docs/guide/start.md) goes step by step, from an
empty folder.

## See it work

From a copy of this repository:

```sh
zig build notes      # the editor of the picture
zig build gallery    # every control
zig build chat       # long messages, photos and a chart
zig build search     # a search over 3,000 records, only with the keyboard
zig build windows    # an app with two windows
zig build bar        # a desktop bar for Hyprland
```

`zig build --help` lists the rest.

## How fast it is

The same app with 3,000 rows, made with four frameworks and used by the same program. Milliseconds from the
input to the frame; lower is better.

| | gpuzi | zui | dvui | GPUI |
| --- | ---: | ---: | ---: | ---: |
| Mouse over a row | 0.18 | 0.19 | 21.5 | 198 |
| A key | 0.24 | **0.19** | 40.7 | 133 |
| Filter | **1.24** | 2.58 | 18.9 | 253 |
| Sort | **1.38** | 2.35 | 21.6 | 202 |
| Start, to the first full frame | 179 | **171** | 317 | 769 |
| At rest, memory (MB) | 130 | **112** | 154 | 344 |

Measured on 2026-12-27, on one computer. What is in bold wins by more than 0.02. What gpuzi changed since then
is not there. The author of gpuzi wrote its app and the one of dvui; the others are by other people. The 3,000
rows are all real elements, which is a hard case on purpose: with a virtual list every one of them is fast.
[docs/BENCHMARKS.md](docs/BENCHMARKS.md) has the six apps that were measured, all the steps, what gpuzi loses,
and how to repeat it.

## How it is tested

A simulator uses every part at random and repeats any failure from its seed. Whole apps are used the same way.
Over 400 mistakes are put in the code on purpose, one at a time, and a check has to notice each one. What is
drawn is compared with pictures. [docs/TESTING.md](docs/TESTING.md) says how.

## Read more

| | |
| --- | --- |
| [docs/guide](docs/guide/README.md) | How to make an app. It is also [a website](https://osmait.github.io/gpuzi/), with a search |
| [docs](docs/README.md) | Everything else that is written, and what each part is for |
| [CONTRIBUTING.md](CONTRIBUTING.md) | How to report an error or send a change |
| [CHANGELOG.md](CHANGELOG.md) | What each version brought |
| [SECURITY.md](SECURITY.md) | How to report a vulnerability in private |

## License

[Apache 2.0](LICENSE). [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md) lists what comes from others.
