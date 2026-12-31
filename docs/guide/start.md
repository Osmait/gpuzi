# Start

## What to install

You need Zig 0.17.1. With another version the build stops and says so.

You also need the `glslc` compiler, and the development files of Vulkan, Wayland, wayland-protocols 1.32 or
newer, xkbcommon, HarfBuzz, FreeType and Fontconfig. In Ubuntu 24.04 they are:

```sh
sudo apt-get install glslc libvulkan-dev libwayland-dev wayland-protocols \
  libxkbcommon-dev libharfbuzz-dev libfreetype-dev libfontconfig-dev
```

On a Mac you need the command line tools of Xcode, and FreeType, HarfBuzz and `pkg-config`. Nothing of Vulkan nor
of Wayland is used there:

```sh
brew install freetype harfbuzz pkgconf
```

To open a window on Linux you need a desktop with Wayland, or with X11, which is being tried, and a driver of Vulkan
1.3. To compile, and to run the tests, you need neither.

In X11 the app also needs `libxcb1` and `libxkbcommon-x11-0`, and `libxcb-cursor0` for the shapes of the pointer.
A desktop with X11 nearly always has them. If one is missing, the app says which one in the terminal.

## A new project

A project is three files. They are in [examples/guide/hello](../../examples/guide/hello), so you can copy the
folder:

```
hello/
  build.zig
  build.zig.zon
  src/main.zig
```

`build.zig.zon` says where gpuzi is. There are two ways.

**As a package.** Take away the line `.dependencies` of the file that you copied, and run this in the folder
of your project. It downloads gpuzi and writes the line, with the commit that you got:

```sh
zig fetch --save git+https://github.com/Osmait/gpuzi
```

Run it again to move to a newer one.

**As a folder,** to read its code or change it. Put a copy of gpuzi beside the folder of your project. The path
starts at the folder of this file:

<!-- from examples/guide/hello/build.zig.zon -->
```zig
.{
    .name = .hello,
    .version = "0.0.0",
    .fingerprint = 0x3610a686ef860312,
    .minimum_zig_version = "0.17.1",
    .dependencies = .{ .gpuzi = .{ .path = "../gpuzi" } },
    .paths = .{ "build.zig", "build.zig.zon", "src" },
}
```

`.fingerprint` is a number of your project. If you change `.name`, remove the line of the fingerprint and
build: Zig stops and says which number to write.

The path must not go through a symbolic link. The shaders are compiled from inside of the folder of gpuzi,
and through a link `glslc` cannot open the file that it has to write.

`build.zig` makes the program, and gives it the module `gpuzi`:

<!-- from examples/guide/hello/build.zig -->
```zig
const std = @import("std");

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});
    const gpuzi = b.dependency("gpuzi", .{ .target = target, .optimize = optimize });
    const app = b.addExecutable(.{
        .name = "hello",
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/main.zig"),
            .target = target,
            .optimize = optimize,
            .imports = &.{.{ .name = "gpuzi", .module = gpuzi.module("gpuzi") }},
        }),
    });
    b.installArtifact(app);
    const run = b.addRunArtifact(app);
    run.setCwd(b.path("."));
    b.step("run", "Open the window").dependOn(&run.step);

    const tests = b.addTest(.{ .root_module = app.root_module });
    const run_tests = b.addRunArtifact(tests);
    run_tests.setCwd(b.path("."));
    b.step("test", "Run the tests").dependOn(&run_tests.step);
}
```

The first build gets three packages that gpuzi needs, so it uses the network.

## A first window

This is all of `src/main.zig`, without its test:

<!-- from examples/guide/hello/src/main.zig -->
```zig
const std = @import("std");
const gpuzi = @import("gpuzi");

const white: gpuzi.Color = .{ .red = 255, .green = 255, .blue = 255 };

const Hello = struct {
    const Context = gpuzi.Context(Hello);

    state: struct {} = .{},

    pub fn describe(_: *const Hello, _: *const Context, builder: *gpuzi.Builder) !void {
        try builder.open(.{
            .style = .{ .align_items = .center, .justify_content = .center },
        });
        try builder.leaf(.{ .text = .{
            .bytes = "Hello",
            .style = .{ .size = 32, .color = white },
        } });
        builder.close();
    }
};
```

<!-- from examples/guide/hello/src/main.zig -->
```zig
pub fn main(init: std.process.Init) !void {
    var ui: gpuzi.Ui = try .init(init.gpa, .{ .entities = &.{.of(Hello, 1)} });
    defer ui.deinit(init.gpa);
    ui.show(try ui.create(Hello, .{}));

    var app: gpuzi.App = undefined;
    try app.init(init.gpa, .{ .title = "Hello", .app_id = "org.example.hello" }, ui.view());
    defer app.deinit();
    try app.run();
}
```

```sh
zig build run     # opens the window
zig build test    # runs the test, without a window
```

There are two parts:

- `Ui` has everything that the app keeps: its entities, texts, images and shortcuts. It knows nothing of
  Wayland or Vulkan.
- `App` is the window. It gets `ui.view()`, which says what to draw. `run` returns when the user closes it.

Both reserve their memory in `init`, and take no more later. So `Ui.init` needs to know how many entities of
each type there may be: `.of(Hello, 1)` is one of `Hello`. [limits.md](limits.md) says more.

`App.init` writes in a variable that is already in its place, which is why it starts as `undefined`. After
`ui.view()` the `ui` must not move either: keep both in `main`, or somewhere else that stays.

## Two things to know from the start

**A text is black unless you say its color.** The window has a dark background, so a text without a color
cannot be seen. Most of the samples use `gpuzi.Theme`, which has the colors of the controls:

```
const theme: gpuzi.Theme = .{};
.text = .{ .bytes = "Hello", .style = theme.text }
```

**A debug build stops when something is wrong.** For example, when a view has more elements than the limit.
Other builds write a warning, and the window stays as it was.

Next: [model.md](model.md).
