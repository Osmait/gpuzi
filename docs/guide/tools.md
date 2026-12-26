# Tests, the inspector and hot reload

## Tests without a screen

`gpuzi.testing.HeadlessApp` is an app without a window. A test gives it a script of what happens, and looks at
the result. Everything between the input and the drawing is the same code as in a real window. It needs
neither a desktop nor a graphics card, and its time is the one of the script, so a test never waits.

<!-- from examples/guide/hello/src/main.zig -->
```zig
test "hello: it draws its five letters" {
    const gpa = std.testing.allocator;
    var ui: gpuzi.Ui = try .init(gpa, .{ .entities = &.{.of(Hello, 1)} });
    defer ui.deinit(gpa);
    ui.show(try ui.create(Hello, .{}));

    var app: gpuzi.testing.HeadlessApp = try .init(gpa, .{});
    defer app.deinit(gpa);
    try app.run(ui.view(), &.{ .{ .time_ns = 1 }, .{ .time_ns = 2 } });
    var letters: u32 = 0;
    for (app.shown()) |shape| letters += @intFromBool(shape.kind == .letter);
    try std.testing.expectEqual(5, letters);
}
```

A script is a list of `gpuzi.testing.Moment`. Each one has a time and, if something happens, an event. When you
write one, remember this:

- An event is drawn only in a later moment. Put some empty ones after each event.
- Each `run` is a new window with the same `Ui`. It has the keyboard only after `focus_gained`, and the
  pointer is nowhere until `pointer_entered`.
- Timers count from the first moment, so start with an empty one.

This is a lot to write each time. `gpuzi.testing.Person` does it for you, and a test says what a person does:

<!-- from examples/guide/menus.zig -->
```zig
test "menus: the question closes with a press outside of it, or does what it says" {
    const gpa = std.testing.allocator;
    var ui: gpuzi.Ui = try .init(gpa, options);
    defer ui.deinit(gpa);
    try show_page(&ui);
    var person: Person = try .init(gpa, &ui);
    defer person.deinit();

    try person.clicks("File");
    try person.clicks("Delete");
    try expect(person.sees("Delete it?"));
    try person.clicks_at(800, 500);
    try expect(!person.sees("Delete it?"));
    try person.clicks("File");
    try person.clicks("Delete");
    try person.clicks("Yes, delete it");
    try expect(person.sees("chosen: delete, and it is gone"));
}
```

It finds things by their names, as a screen reader does. So what it cannot find, a person who does not see
cannot find either. An image has no name until you say it, with `builder.say`.

`person.clicks` presses the middle of what is seen of a thing. When all of it is cut or scrolled away, or something
else is over it, the answer is `error.NotSeen`, because nobody could press it.

`person.write_tree` writes all that a screen reader finds as text, with a line for each thing: its role, its
name, its value and its states. The order and the words are always the same, so a test can compare it with a
file. What is written in a private field is not told. `gpuzi.testing.write_tree` does the same for
`ui.reading(window)` of an app that is open.

<!-- from examples/guide/form.zig -->
```zig
test "form: what a screen reader finds is what the file says" {
    const gpa = std.testing.allocator;
    var ui: gpuzi.Ui = try .init(gpa, options);
    defer ui.deinit(gpa);
    try show_form(gpa, &ui);
    var person: Person = try .init(gpa, &ui);
    defer person.deinit();
    try person.writes("Ada");
    try person.clicks("Plan");

    var tree: std.Io.Writer.Allocating = .init(gpa);
    defer tree.deinit();
    try person.write_tree(&tree.writer, .{});
    try std.testing.expectEqualStrings(@embedFile("form.tree"), tree.written());
}
```

With `.has_places = true` each line also says where the thing is and what it measures. Do that only with fonts
of your own, because a text is not as wide in every computer.

What comes from outside is an event too. With `sources.is_scripted` nothing real is opened, and the test says
what arrives:

<!-- from examples/guide/work.zig -->
```zig
test "work: the page shows what the thread says, which here is a script" {
    const gpa = std.testing.allocator;
    var scripted = options;
    // Nothing is opened: the test says what arrives.
    scripted.sources.is_scripted = true;
    var ui: gpuzi.Ui = try .init(gpa, scripted);
    defer ui.deinit(gpa);
    var job: Job = .{};
    _ = try show_page(&ui, &job);
    var person: Person = try .init(gpa, &ui);
    defer person.deinit();

    try person.clicks("Start");
    try expect(person.sees("0 %, 0 s, working"));
    try person.waits(1_500);
    try person.hears(.{ .message = .{ .channel = channel, .what = .line, .bytes = "40" } });
    try expect(person.sees("40 %, 1 s, working"));
    try person.hears(.{ .message = .{ .channel = channel, .what = .closed } });
    try person.waits(3_000);
    try expect(person.sees("40 %, 1 s, resting"));
}
```

`ui.read(entity).?.state` is what came of it, for what is not seen in the window.

The fonts are those of the computer, so do not test exact sizes of texts. If you need them, bring a font
with `FontFamily.bytes`.

## The inspector

In a debug build, Ctrl+Shift+I in any window says what is under the pointer: which line of your code made it,
its size, and what it is inside of.

| Key or button | What it does |
| --- | --- |
| Click | Holds the element, or lets it go |
| Up, Down | The element around it, or the first one inside |
| Left, Right | The one before, or the one after |
| Enter | Copies the file and the line, or opens them if you gave `on_open` |
| M | How much of each limit the window uses, and the views that use the most |
| T | Stops the app and goes back in time: Left and Right for each moment, Enter to go on from there |
| Escape | Closes it |

It needs fonts: an app with `.fonts = null` has no inspector. `Ui.Options.inspector = null` turns it off.

Going back in time brings back the `state` of every entity. What is in `data` stays as it is now, unless the
type has `snapshot` and `restore`.

## Code that loads again

A debug build can load its views again while the window is open, with its state. The project of
[examples/guide/reload](../../examples/guide/reload) does it. It needs three things.

The views are in a file of their own, with the list of entities:

<!-- from examples/guide/reload/src/views.zig -->
```zig
/// The app and the library have to agree on this list.
pub const entities: []const gpuzi.Kind = &.{.of(Page, 1)};
```

Another file is the root of a library with the same views:

<!-- from examples/guide/reload/src/code.zig -->
```zig
const gpuzi = @import("gpuzi");
const views = @import("views.zig");

comptime {
    gpuzi.export_code(views.entities);
}
```

And the app says where that library will be. `ending` is `.so`, and `.dylib` on a Mac:

<!-- from examples/guide/reload/src/main.zig -->
```zig
pub fn main(init: std.process.Init) !void {
    var ui: gpuzi.Ui = try .init(init.gpa, .{
        .entities = views.entities,
        .reload = .{ .path = "zig-out/lib/libviews" ++ ending },
    });
    defer ui.deinit(init.gpa);
    ui.show(try ui.create(views.Page, .{}));

    var app: gpuzi.App = undefined;
    try app.init(init.gpa, .{ .title = "Reload", .app_id = "org.example.reload" }, ui.view());
    defer app.deinit();
    try app.run();
}
```

`build.zig` compiles both. This is the part of the library:

<!-- from examples/guide/reload/build.zig -->
```zig
// Only a debug build loads its code again.
if (optimize == .debug) {
    const code = b.addLibrary(.{
        .name = "views",
        .linkage = .dynamic,
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/code.zig"),
            .target = target,
            .optimize = optimize,
            .imports = &.{.{ .name = "gpuzi", .module = gpuzi }},
        }),
    });
    const install = b.addInstallArtifact(code, .{});
    b.step("code", "Compile the views for a window that is open").dependOn(&install.step);
    // Its folder has to be there before the app starts.
    run.step.dependOn(&install.step);
}
```

Then use two terminals:

```sh
zig build run            # the window
zig build code --watch   # compiles the views each time that you save
```

The state goes on only while it has the same fields. If you change them, or add a type of entity, the old
code goes on and a warning says to start the app again. The folder of the library must be there before the
app starts.

## What gpuzi says

When something does not fit or the desktop refuses it, the window goes on and gpuzi writes a warning. All of
them have the scope `gpuzi`, as in `warning(gpuzi): nothing was copied: TooLong`, so you can choose them apart
from yours. In the file with your `main`, `std_options` with
`.log_scope_levels = &.{.{ .scope = .gpuzi, .level = .err }}` leaves only its errors.
