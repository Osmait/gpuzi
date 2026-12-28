# Time, threads and the desktop

The programs of this page are [work.zig](../../examples/guide/work.zig),
[files.zig](../../examples/guide/files.zig) and [tray.zig](../../examples/guide/tray.zig).

## Timers

`context.timers().after(handler, nanoseconds)` runs a handler once, and `every` runs it again and again. Both
return a `Timer`, to stop it with `cancel`. There may be 64 at the same time, and then you get
`error.TimersFull`.

<!-- from examples/guide/work.zig -->
```zig
pub fn start(page: *Page, context: *Context) void {
    if (page.state.is_working) return;
    page.state.is_working = true;
    page.state.percent = 0;
    page.state.seconds = 0;
    // Without a timer free the seconds do not move, and the rest works.
    page.state.timer = context.timers().every(context.on(.tick), std.time.ns_per_s) catch .none;
    context.notify();
    // Without one, the app hears that the channel closed.
    const end = page.data.channels.open_pair(channel, .lines) orelse return;
    page.data.job.start(end) catch end.close();
}
```

`context.now_ns()` is the time of the last event. Use it, and not the clock of the system: in a test the time
is the one that the test says. It does not say what day it is. For that, set `sources.time_of_day` in the
options and call `ui.hear_time(entity.on(.name))`.

For something that moves, do not use a timer. Call `context.next_frame()` in `describe` for as long as it
moves, and work out the place from `context.now_ns()`.

## Threads

Nothing of gpuzi may be used from another thread. A handler that takes long stops the window, so long work
goes in a thread, which tells how it goes by writing lines in a **channel**.

You say how many channels there are, with the longest line of each one, in bytes:

<!-- from examples/guide/work.zig -->
```zig
const options: gpuzi.Ui.Options = .{
    .entities = &.{.of(Page, 1)},
    // One channel, with lines of 32 bytes at most.
    .sources = .{ .channels = &.{32} },
};
```

There may be four, and hot reload takes one of them. A `gpuzi.ChannelIndex` says which one: `.of(0)` is the first
of `sources.channels`. `open_pair` in the code above opens the channel and
returns its other end, a `gpuzi.ChannelEnd`, for the thread. The thread writes lines there with `send`, and
closes it at the end:

<!-- from examples/guide/work.zig -->
```zig
/// Adds many numbers, and writes a line with each hundredth part that is done.
fn work(job: *Job, end: gpuzi.ChannelEnd) void {
    // The app then hears that the channel closed.
    defer end.close();
    var sum: u64 = 0;
    for (1..101) |percent| {
        if (job.is_stopped.load(.monotonic)) return;
        for (0..1_000_000) |number| sum +%= number *% percent;
        std.mem.doNotOptimizeAway(sum);
        var room: [8]u8 = undefined;
        const line = std.fmt.bufPrint(&room, "{d}\n", .{percent}) catch unreachable;
        // Without anybody at the other end there is nothing more to do.
        if (!end.send(line)) return;
    }
}
```

`ui.listen` says which function hears that channel:

<!-- from examples/guide/work.zig -->
```zig
fn show_page(ui: *gpuzi.Ui, job: *Job) !gpuzi.Entity(Page) {
    const page = try ui.create(Page, .{
        .data = .{ .channels = ui.channels(), .job = job },
    });
    ui.listen(channel, page.on(.hear));
    ui.show(page);
    return page;
}
```

<!-- from examples/guide/work.zig -->
```zig
/// `main` says that what comes through the channel is for this one.
pub fn hear(page: *Page, context: *Context, what: gpuzi.ChannelNews) void {
    switch (what) {
        // Gone when this returns, so what matters is kept now.
        .line => page.state.percent = std.fmt.parseInt(u32, context.told(), 10) catch return,
        // The next line says how far it is.
        .lost => {},
        .closed => {
            page.data.job.finish(page.data.channels);
            _ = context.timers().cancel(page.state.timer);
            page.state.is_working = false;
        },
    }
    context.notify();
}
```

`context.told()` is the line, without its end. It is gone when the function returns, so copy what you keep.

An entity that uses channels keeps a pointer to them. A pointer cannot be in the state, so it goes in `data`:

<!-- from examples/guide/work.zig -->
```zig
/// Pointers go here: the state has none.
data: struct { channels: *gpuzi.Channels, job: *Job },

/// Both belong to `main`.
pub fn deinit(page: *Page) void {
    page.* = undefined;
}
```

A line is for something short. For a large result, write it in memory that the thread and the entity know,
and send a line that says that it is there.

Before `ui.deinit`, the thread has to end, as `main` of the sample does with `defer job.finish(ui.channels())`.
Close the channel before you wait for the thread. It may be waiting in `send` until the app reads, or in
`receive` until the app says something, and only that wakes it:

<!-- from examples/guide/work.zig -->
```zig
/// Before the memory that it uses goes away.
fn finish(job: *Job, channels: *gpuzi.Channels) void {
    job.is_stopped.store(true, .monotonic);
    // It may be waiting in `send` for the app to read, and nobody does any more.
    channels.close(channel);
    if (job.thread) |thread| thread.join();
    job.thread = null;
}
```

A channel also talks to another program, through a socket with a path: `channels.open(channel, path, .lines)`
and `channels.send`. [bar.zig](../../examples/bar.zig) does it with Hyprland.

`send` never waits, to a thread or to another program. Up to 128 KiB always go at once, if the other side has read
what was sent before. With more than fits the channel closes, so send something longer in parts, each one when the
other side answers that it has the one before.

## Asking the desktop

Dialogs of files, links and notices come from the desktop. They need this option:

<!-- from examples/guide/files.zig -->
```zig
const options: gpuzi.Ui.Options = .{
    .entities = &.{.of(Page, 1)},
    // Without it, asking for files, a link or a notice stops the program.
    .sources = .{ .desktop = .{ .name = "Files", .id = "org.example.files" } },
};
```

**Without `.desktop`, asking stops the program**, with a message that says what is missing. `.id` is the name
of the `.desktop` file of your app.

<!-- from examples/guide/files.zig -->
```zig
pub fn ask(page: *Page, context: *Context, wish: Wish) void {
    switch (wish) {
        .open => context.choose_files(.{
            .kind = .open,
            .title = "Open a picture",
            .filters = &.{.{ .name = "Pictures", .patterns = &.{ "*.png", "*.jpg" } }},
        }, context.on(.answered)),
        .show => context.open_file(page.text()),
        .link => context.open_link("https://example.org/"),
        .notice => _ = context.show_notice(.{ .title = "It is done" }, context.on(.noticed)),
        .copy => context.copy(page.text()),
        .paste => context.ask_paste(context.on(.pasted)),
        .sign_in => context.find_secret("https://example.org/", context.on(.signed_in)),
    }
}
```

The answer comes later, to the function that you name. One that takes something else does not compile:

<!-- from examples/guide/files.zig -->
```zig
pub fn answered(page: *Page, context: *Context, answer: gpuzi.FilesAnswer) void {
    page.state.answer = answer;
    var paths = context.told_paths();
    page.keep(paths.next() orelse "");
    context.notify();
}
```

`.kind` may be `.open`, `.open_many`, `.save` or `.folder`. The answer is `.failed` when the desktop has no
such dialog. `told_paths` has the paths, and they are gone when the function returns. gpuzi does not read
or write the file: that is for your program.

`open_file` opens a file in the program that the person has for it, and `show_in_folder` shows where it is.
A file that is a program may be run, so give `open_file` only what the person can trust: not a path that came
from outside. Neither says whether it worked, and `open_link` does not either.

An app may ask for any of them, or show a notice, and close at once, as a launcher does. In Linux `app.run` then
returns when the desktop has taken it, or after one second.

## Passwords

`context.keep_secret(place, .{ .account = …, .secret = … }, handler)` gives a password to whoever keeps those
of the person, such as GNOME Keyring, KWallet or the keychain of a Mac. `find_secret` asks for it, and
`forget_secret` takes it away. The person may have to unlock them first:

<!-- from examples/guide/files.zig -->
```zig
pub fn signed_in(page: *Page, context: *Context, answer: gpuzi.SecretAnswer) void {
    // `told_secret().secret` is the password, which is wiped when this returns.
    page.keep(if (answer == .done) context.told_secret().account else "Nobody signed in");
    context.notify();
}
```

The answer is `.done`, `.nothing`, `.refused` or `.failed`. A place has one account, so an app with two in the
same place gives each one a place of its own. Ask one thing at a time: a second question before the answer of
the first one is dropped, with a warning.

## What the computer says

A view that reads one of these is described again when it changes. All of them need `.desktop`:

| Call | What it says |
|---|---|
| `context.text_scale()` | How much larger than usual the person wants the texts. Multiply your sizes by it |
| `context.reduces_motion()` | Whether what moves should be still |
| `context.saves_power()` | Whether to spend as little as possible. Needs `.hears_power = true` |
| `context.heat()` | How hot the computer is, only on a Mac. Needs `.hears_power = true` |
| `context.keyboard_layout()` | What the keyboard writes with, such as "English (US)" |
| `context.display(number)` | A screen: its name, place, size, scale and speed |
| `context.title_buttons()` | Which buttons a title bar has, and at which side |

`context.window_state()` also says whether the window `is_hidden`, and the number of the `display` that it is
in. `ui.hear_sleep(page.on(.slept))` tells `true` before the computer sleeps and `false` after it woke up,
with `.hears_power = true`. The computer does not wait for the app.

`TitleBar` puts its buttons as the person has them in other windows with `.buttons = .of_desktop` in its data.
`context.ask_window(.ring_bell)` makes the sound of something that cannot be done.

## Dark or light

`context.color_scheme()` says what the person prefers, and a view that reads it is described again when that
changes. That is enough for what paints with those colors. A `TextField` keeps its colors in its options, so
somebody has to give it the new ones. `ui.hear_color_scheme(page.on(.recolor))` tells it at the start, if the
desktop says it, and each time that it changes. This is from [colors.zig](../../examples/guide/colors.zig):

<!-- from examples/guide/colors.zig -->
```zig
pub fn recolor(page: *Page, context: *Context, scheme: gpuzi.ColorScheme) void {
    var field = context.lease(page.state.field) orelse return;
    defer field.release();
    const letters = if (scheme == .light) dark else light;
    field.value.data.options.text.color = letters;
    field.value.data.options.caret_color = letters;
    field.context.notify();
}
```

Both need `.sources = .{ .desktop = .{ .name = "…" } }` in the options of the `Ui`. Without it `color_scheme` is
always `.unknown`, and `hear_color_scheme` stops the program.

## A window that lets the desktop through

With `backdrop`, what is behind the window is seen where the background has some transparency: `.clear` as it
is, and `.blurred` out of focus. A desktop that does not blur shows it clear.

<!-- from examples/guide/glass.zig -->
```zig
fn open(gpa: std.mem.Allocator, ui: *gpuzi.Ui) !void {
    var app: gpuzi.App = undefined;
    try app.init(gpa, .{
        .title = "Glass",
        .app_id = "org.example.glass",
        .size = .{ .width = 420, .height = 320 },
        // Without some transparency here nothing would be seen through it.
        .background = night.faded(0.6),
        .backdrop = .blurred,
    }, ui.view());
    defer app.deinit();
    try app.run();
}
```

`context.ask_window(.{ .backdrop = .solid })` changes it while the window is open. With `.solid` the
transparency of the background does not count, so an app says one from the start and only changes this.

`WindowAsked.backdrop` is for the other windows. Their `display`, and `App.Options.display` for the first one,
say the screen, with the number that `context.display` takes. `.display` is a command too. On Linux the
desktop places the windows, and the number only counts for one that takes the whole screen.

## An app that goes on without a window

An app that has something to do while nobody looks at it puts its icon in the tray: the corner of a Linux
desktop, and the end of the bar of menus of a Mac. It also may hear a few keys while any other app has the focus.
Both have their room from the start:

<!-- from examples/guide/tray.zig -->
```zig
const options: gpuzi.Ui.Options = .{
    .entities = &.{.of(Page, 1)},
    .sources = .{
        .desktop = .{
            .name = "Clock",
            .id = "org.example.clock",
            // The usual room for an icon with its menu, and one shortcut.
            .tray = .{},
            .global_shortcuts = 1,
        },
    },
};
```

Ask for them before the app runs with `Ui.show_tray` and `Ui.ask_global_shortcuts`, and from a view with the same
names in `context`:

<!-- from examples/guide/tray.zig -->
```zig
fn start(ui: *gpuzi.Ui) !void {
    const page = try ui.create(Page, .{});
    ui.show(page);
    ui.hear_close(.main, page.on(.close_asked));
    try ui.show_tray(tray_with(&menu_with(false)), page.on(.hear_tray));
    try ui.ask_global_shortcuts(&.{
        .of("Show the clock", Global.show, "ctrl+alt+k"),
    }, page.on(.hear_shortcut));
}
```

The picture of the icon is some pixels: 36 on each side are the exact ones for most Macs. With `is_symbol` a Mac only
takes its shape, and paints it as the rest of the bar. The menu has the same items as the menus of a Mac, but who
showed the tray hears what is chosen in it, because there may be no window to answer:

<!-- from examples/guide/tray.zig -->
```zig
pub fn hear_tray(page: *Page, context: *Context, news: gpuzi.TrayNews) void {
    switch (news.what) {
        .shown => page.state.has_tray = true,
        .missing => {
            page.state.has_tray = false;
            // Without its icon nobody could find the app again.
            context.raise_window(.main);
        },
        .pressed => context.raise_window(.main),
        .chosen => page.choose(context, news.as(Entry).?),
    }
}
```

To put a mark in the menu, or to change the picture, show it again. A click opens the menu. With
`.click = .is_told` the app hears `.pressed` instead, and the other button opens the menu.

**The window does not close: it hides.** `context.hide_window(.main)` takes it off the screen, and
`context.raise_window(.main)` brings it back in front of the others. Closing the first window ends the app, as always.
Hide it only after `.shown`, and always give a way to end:

<!-- from examples/guide/tray.zig -->
```zig
pub fn close_asked(page: *Page, context: *Context) void {
    const goes_on = page.state.has_tray and !context.is_quit_asked();
    if (goes_on) context.hide_window(.main) else context.close_window(.main);
}
```

`context.is_quit_asked()` is true when it is not about the window but about the app: the Quit of the Dock and of the
menus of a Mac, and the end of the session. An app that hides then would stop the person from ending their session.
`ui.hide_window(.main)`, before the app runs, is for one that starts without a window.

A shortcut has a name, which is the one of its value in the enum, a description that the person may read, and the keys
that the app would like. The person may choose others, so show the ones that come with `.ready`:

<!-- from examples/guide/tray.zig -->
```zig
pub fn hear_shortcut(page: *Page, context: *Context, news: gpuzi.GlobalShortcutNews) void {
    switch (news.what) {
        .ready => page.keep_keys(context.told()),
        .refused, .missing => page.keep_keys(""),
        .pressed => context.raise_window(.main),
    }
    context.notify();
}
```

`ask_global_shortcuts` takes all of them at once, instead of the ones of before. With an empty list they are let go.

Where it does not work, the app hears it and goes on:

| | On a Mac | On Linux |
|---|---|---|
| The tray | Always there. When the bar is full the system hides icons, and tells nobody | `.missing` where no bar shows icons, as in GNOME without its extension, and `.shown` when one starts later |
| Global shortcuts | `.refused` when the system uses the keys, when another app has them for itself alone, when the keyboard cannot write them, and when nothing is held with a key other than F1 to F12. If another app shares them, both hear them, and nobody says so | The portal of the desktop asks the person, and what they chose comes with `.ready`. `.refused` when they say no, `.missing` where the portal does not have them. In Hyprland no key is bound by itself: the person writes one in its settings, and `.ready` comes without keys |
| `hide_window` | Always. Opening the app again shows it | Always, also a bar of the desktop. When it comes back the desktop places it as a new one |
| `is_quit_asked` | Always | Always false, so put a Quit in the menu |

In a test, `person.app.tray()` and `person.app.global_shortcuts()` have what the app asked for,
`person.app.hidden_windows` which windows are hidden, and `person.hears` says what the desktop does.

## What only a Mac has

The menus at the top of the screen are data. An item of the app is an action, as in the shortcuts: whoever
answers the action does it, its keys are written beside it, and it is gray while nobody answers. The `system`
ones are done by the system, and have the keys that people expect:

<!-- from examples/guide/mac.zig -->
```zig
const menus: gpuzi.AppMenus = .{
    .bar = &.{
        .{ .title = "Notes", .items = &.{
            .{ .system = .{ .title = "About Notes", .does = .about } },
            .line,
            .{ .system = .{ .title = "Hide Notes", .does = .hide } },
            .{ .system = .{ .title = "Quit Notes", .does = .quit } },
        } },
        .{ .title = "File", .items = &.{
            .of("Open…", Action.open),
            .of("Save", Action.save),
        } },
        .{ .title = "Window", .items = &.{
            .{ .system = .{ .title = "Minimize", .does = .minimize } },
        } },
    },
    .dock = &.{.of("Open…", Action.open)},
};
```

`Ui.set_menus` shows them. An app that says nothing has one menu, with only Quit. They are data that has to stay
while the app runs, so to put a mark (`is_checked`) call it again with others.

<!-- from examples/guide/mac.zig -->
```zig
fn start(ui: *gpuzi.Ui) !void {
    const page = try ui.create(Page, .{});
    ui.show(page);
    ui.set_menus(menus);
    ui.hear_links(page.on(.take_links));
}
```

`Ui.hear_links` is for what the system gives the app to open: its own links, and files that are opened with it.
Which links are its own is said where it is packed: see [packing.md](packing.md). On Linux they come with the
arguments, and [one process](#only-one-process) gives them to the same handler.

Each one is a file, with its whole path, or a link as it was written. A file of another computer is a link too, such
as `file://server/notes.txt`.

<!-- from examples/guide/mac.zig -->
```zig
    /// A file that was let go over the icon of the app, or a link of its own.
    pub fn take_links(page: *Page, context: *Context) void {
        var links = context.told_links();
        while (links.next()) |given| switch (given) {
            .file => |path| page.show(context, path),
            // This app declares none.
            .link => {},
        };
    }
```

All of these do nothing on Linux, so an app calls them without asking where it is:

| What | How |
| --- | --- |
| The file in the title bar, and the dot of changes | `context.tell_document(path)`, `.edited` |
| The recent files of the Dock | `context.add_recent_file(path)` |
| A file seen without opening it | `context.preview_file(path)` |
| Windows that are tabs of one | `App.Options.mac.tabs`, and `.tab` |
| The three buttons at another place | `.system_buttons`, in a title bar of the app |
| A window that is always light or dark | `.system_scheme` |
| Emoji and symbols | `.show_symbols` |
| An app without an icon in the Dock | `App.Options.mac.in_dock = false` |

Those that begin with a point are for `context.ask_window`.

What a person looks for goes from app to app there: `context.keep_search(bytes)` when they look for it, and
`context.ask_search(handler)` when the app comes to the front. On Linux only the app itself hears it.

An app that wants to start again, after an update, starts its own program in `main` when `App.run` returns.

## Only one process

On Linux each link and each file that is opened starts the program again. For an app that wants all of them in the
same process, `give_to_first` is the first thing after `Ui.init`:

<!-- from examples/guide/once.zig -->
```zig
    const arguments = try init.minimal.args.toSlice(init.arena.allocator());
    var ui: gpuzi.Ui = try .init(init.gpa, options);
    defer ui.deinit(init.gpa);
    // Before anything is opened. The other process has them, and its window comes to the front.
    if (try ui.give_to_first(arguments[1..])) return;
```

When another process of the app is there it gets the arguments, its first window comes to the front, and this one
ends. Otherwise this is the first one, and `Ui.hear_links` tells it its own arguments and later those of the others.
A path arrives as a file. There are no links when somebody started the app again only to see it.

- `id` in `sources.desktop` is the name by which they find each other: the one of the `.desktop` file, with a dot in
  it, as `org.example.notes`.
- A `.desktop` file that you write yourself needs the line `StartupNotify=true`. Without it GNOME gives no word for
  the window, and it stays behind the others. The one of a packed app has it.
- Without a session bus, or when the other process does not answer in two seconds, the app opens as always.
- A Mac starts an app only once by itself, and the same code works there.

## The clipboard

`context.copy(bytes)` copies a text. To paste, ask for it and name the handler that gets the answer. It is
`.pasted`, `.nothing`, `.too_long` or `.failed`, and the text is in `context.told()`:

<!-- from examples/guide/files.zig -->
```zig
pub fn pasted(page: *Page, context: *Context, answer: gpuzi.PasteAnswer) void {
    page.keep(if (answer == .pasted) context.told() else "Nothing to paste");
    context.notify();
}
```

A `TextField` already copies and pastes by itself. Files that are dropped on an element come through
`keys.on_drop` and `context.told_paths()`: see [shelf.zig](../../examples/shelf.zig).
