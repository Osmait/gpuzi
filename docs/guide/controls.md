# Controls, keyboard and menus

The programs of this page are [form.zig](../../examples/guide/form.zig),
[menus.zig](../../examples/guide/menus.zig), [dialog.zig](../../examples/guide/dialog.zig) and
[stage.zig](../../examples/guide/stage.zig).

## The controls that there are

`Button`, `CheckBox`, `Switch`, `RadioGroup`, `Slider`, `Select`, `TextField`, `TextArea`, `MenuButton`,
`ContextMenu`, `Tooltip`, `Dialog` and `TitleBar`. Each one is an entity with its own view, so you create it,
keep its `Entity` and show it with `.view`. `ProgressBar` and `Line` are not entities: `(gpuzi.ProgressBar{ .done
= 0.5 }).add(builder)` puts one where you are.

A `TitleBar` is a strip over the window, for where the desktop draws none. For the design of most apps of a Mac, with
the three buttons inside of the side bar, see
[a window without a strip for its title](outside.md#a-window-without-a-strip-for-its-title).

Each type goes in the list of entities. Some of them open something that is an entity too, and it has to be
in the list as well:

| Control | Also needs |
| --- | --- |
| `Select` | `SelectList` |
| `MenuButton`, `ContextMenu` | `Menu`, one for each menu inside of another |
| `Tooltip` | `TooltipText` |

**If you forget one, the program stops when the user opens it**, and not when it starts.

A `Select` with more than twelve options shows twelve of them and scrolls. Then each one takes one line, and
what does not fit ends in "…".

A form may have a question that nobody has answered yet. `chosen` is 0 without saying it, which is the first
option. With `.chosen = gpuzi.RadioGroup.none`, or `gpuzi.Select.none`, there is none until the person chooses one.

The options of a `Select` may change, also while its list is open, as when an answer of the network arrives. Lease
it and call `select.value.set_options(&select.context, options, chosen)`, where `chosen` is the number that the
chosen one has in the new ones. The list shows them at once, and the old ones may be freed when it returns. If you
write `data.options` yourself, an open list closes with the next click or key without choosing anything, and the
old ones have to stay until then.

<!-- from examples/guide/form.zig -->
```zig
const options: gpuzi.Ui.Options = .{
    .entities = &.{
        .of(Form, 1),
        .of(gpuzi.TextField, 1),
        .of(gpuzi.CheckBox, 1),
        .of(gpuzi.Select, 1),
        // What a select opens is an entity too.
        .of(gpuzi.SelectList, 1),
        .of(gpuzi.Button, 1),
    },
    .shortcuts = gpuzi.shortcuts(Action, .{
        .{ "primary+s", .save },
        .{ "primary+l", .clear },
    }),
};
```

## Making one and hearing it

<!-- from examples/guide/form.zig -->
```zig
fn show_form(gpa: std.mem.Allocator, ui: *gpuzi.Ui) !void {
    const name = try create_field(gpa, ui);
    const news = try ui.create(gpuzi.CheckBox, .{ .data = .{ .label = "Send me news" } });
    const plan = try ui.create(gpuzi.Select, .{
        .data = .{ .options = &plans, .name = "Plan" },
    });
    const save = try ui.create(gpuzi.Button, .{ .data = .{ .label = "Save" } });
    const form = try ui.create(Form, .{
        .state = .{ .name = name, .news = news, .plan = plan, .save = save },
    });
    connect(ui, form);
    ui.show(form);
    ui.ask_focus(name, gpuzi.TextField.key);
}
```

- What a control shows is in `data`: its label, its options and its `theme`. The letters of the label and of
  the options are not copied, so they have to stay as long as the control.
- What it is now is in `state`: `is_on`, `chosen`, `value`, `is_enabled`.
- `on_press`, `on_change`, `on_submit` and `on_choose` are handlers in its state. `on_change` gives the new
  value, and `ignoring` is for a function that does not take it. The controls are made before
  the view that shows them, so you give them the handler afterwards, with a lease:

<!-- from examples/guide/form.zig -->
```zig
/// The controls are made before the form, so each one hears of it here.
fn connect(ui: *gpuzi.Ui, form: gpuzi.Entity(Form)) void {
    const state = ui.read(form).?.state;
    var name = ui.lease(state.name).?;
    defer name.release();
    name.value.state.on_change = form.on(.changed);
    name.value.state.on_submit = form.on(.save);
    var news = ui.lease(state.news).?;
    defer news.release();
    news.value.state.on_change = form.on(.changed).ignoring(bool);
    var plan = ui.lease(state.plan).?;
    defer plan.release();
    plan.value.state.on_change = form.on(.changed).ignoring(u32);
    var save = ui.lease(state.save).?;
    defer save.release();
    save.value.state.on_press = form.on(.save);
}
```

The handler gets no value. Read it from the control: `context.read(form.state.plan).?.state.chosen`.

## Text fields

A field reserves all of its memory when it is made, so it takes an allocator and may fail:

<!-- from examples/guide/form.zig -->
```zig
fn create_field(gpa: std.mem.Allocator, ui: *gpuzi.Ui) !gpuzi.Entity(gpuzi.TextField) {
    var field: gpuzi.TextField = try .init(gpa, .{
        .bytes_max = 64,
        .placeholder = "Name",
        .text = theme.text,
        .caret_color = theme.text.color,
        .border_focused = theme.focus,
        .box = .{
            .style = .{ .padding = theme.padding },
            .fill = theme.surface,
            .radius = theme.radius,
            .border_width = 1,
            .border_color = theme.border,
        },
    });
    // It is of the store only once it is there.
    errdefer field.deinit();
    return ui.create(gpuzi.TextField, field);
}
```

- `box` is the element around the text. Without it there is only text, without a border or a background. The
  field keeps it, so what its `scroll` and its `paint` point to has to stay as long as the field: a constant,
  and not something made on the way.
- `text` and `caret_color` are black by default, so give both.
- With `.hides_pointer = true` in `Ui.Options` the pointer goes away while somebody writes, until it moves.
- What does not fit in `bytes_max` is left out whole, and `on_too_long`, in the state of the field, hears of it.
  Without that handler nobody is told. It is 4 KiB by default, and 16 KiB is the most that a `TextField` may have.
- `field.text()` is what is written. It stays until the field changes.
- `set_text` changes it from the code. It does not call `on_change`, and it clears what undo knows.
- `is_private` keeps what is written out of recordings. **It is still shown in the window**: there is no field
  that shows dots.

`TextArea` is the same with many lines. Give its `box` a height, or let it grow into what is left, and it
scrolls.

## Shortcuts

Shortcuts are the values of an enum of yours, up to 64. You say the keys once, in `Ui.Options.shortcuts`, as
`form.zig` does above. Names are as in `"ctrl+shift+s"`, `"alt+left"`, `"f5"` or `"page_down"`. A
name that does not exist does not compile. `"primary+s"` is the usual key of the system: ctrl+s on
Linux and command+s on macOS.

An element says which ones it answers:

<!-- from examples/guide/form.zig -->
```zig
pub fn describe(form: *const Form, context: *const Context, builder: *gpuzi.Builder) !void {
    try builder.open(.{
        .key = page_key,
        .style = .{ .padding = .all(24), .gap = 12, .align_items = .start },
        .keys = &.{ .answers = context.answers(Action, std.enums.values(Action), .act) },
    });
    try builder.leaf(.{
        .style = .{ .width = .{ .points = 240 } },
        .view = form.state.name.view(),
    });
    try builder.leaf(.{ .view = form.state.news.view() });
    try builder.leaf(.{ .view = form.state.plan.view() });
    try builder.leaf(.{ .view = form.state.save.view() });
    var room: [256]u8 = undefined;
    try builder.leaf(.{ .text = .{
        .bytes = form.summary(context, &room),
        .style = theme.text,
    } });
    builder.close();
}
```

<!-- from examples/guide/form.zig -->
```zig
/// What the shortcuts do.
pub fn act(form: *Form, context: *Context, action: Action) void {
    switch (action) {
        .save => form.save(context),
        .clear => form.clear(context),
    }
}
```

The element with the focus is asked first, then those around it. So a shortcut for the whole window goes in
the first element of the view that fills it. That one is asked too when nothing has the focus.

A shortcut may have two keys, with a space between them: `"primary+k primary+s"`. The first one waits one second
for the second one. If that one does not come, or is another, the first one does what it does alone.

A first key that does nothing alone waits for as long as it takes, as the prefix of a terminal multiplexer does, and
a second key that goes with none is not written anywhere. An app says so with `.nothing`:

```text
.{ "ctrl+b", .nothing },
.{ "ctrl+b c", .new_page },
.{ "ctrl+b %", .split },
```

`Context.first_key` is the key that waits, and who reads it is described again when that changes, to show what may come
after it.

Copying, pasting, undo, the arrows and the pages in a control and the keys of a menu work without doing anything.

### Shortcuts of the person

An app may take its keys from a text, such as a file of the person: `gpuzi.read_shortcuts` reads one shortcut in
each line, its keys first and then the name of the action.

```text
// Keys of mine.
f2 more // And this is why.
primary+k primary+m more
primary+down -
```

The last line leaves those keys without what they usually do, in the app and in its controls: with `primary+z -`
no field undoes any more. The usual ones that the text does not name stay as they were. A key alone also takes
away the usual ones of two that begin with it, because it would wait one second for them. Whoever wants both
writes both. A first key that only waits is written `ctrl+b -`, with the ones of two after it.

A capital letter is the small one: `ctrl+Ñ` is `ctrl+ñ`, and with shift it is `ctrl+shift+ñ`. A sign that needs
shift is named by what it writes, without the shift: `ctrl++`, `ctrl+?`.

This is in [keys.zig](../../examples/guide/keys.zig), which reads them each time that the text changes:

<!-- from examples/guide/keys.zig -->
```zig
/// Each time that the text changes. A line that is half written is only left out.
pub fn read_keys(counter: *Counter, context: *Context) void {
    const text = context.read(counter.state.field).?.text();
    var room: [shortcuts_max]gpuzi.Shortcut = undefined;
    const read = gpuzi.read_shortcuts(Action, text, usual, &room) catch return;
    // There is as much room in the app as here.
    context.set_shortcuts(read.list) catch unreachable;
    counter.state.wrong_line = if (read.wrong) |wrong| wrong.line else null;
    context.notify();
}
```

- `Ui.Options.shortcuts_max` says how many there may be. It is 0 without saying it, and then they cannot
  change.
- `read.wrong` has the first line that is not a shortcut, the word that is wrong and why. `read.wrong_count`
  says how many there are. The other lines work.
- `ui.set_shortcuts` does the same before the app opens.
- `context.shortcuts()` has the ones of now, for a page of help. `shortcut.write(&room)` says its keys, which may
  be two: `ctrl+k ctrl+m`. The menus at the top of a Mac show the new ones by themselves.
- For an app with several enums, read one text for each and join the lists. `gpuzi.TextAction` and the others
  of the controls can also be read so.

Who shows something else while a key is held hears it with `ui.hear_modifiers(handler)`, and a click reads
`context.modifiers()`. `context.has_caps_lock()` says while describing whether the capitals are on.

## The focus

Tab and shift+tab move it. Enter and space press what has it. An element of yours takes it with a `key`, and
with `.takes_focus = true` in its `keys`. `builder.has_focus(key)` says whether it has it now, to paint a
border.

Tab goes in the order in which the elements are described. Three fields of `keys` change it:

- `tab_index`: the lowest one goes first. It is 0 without saying it.
- `groups_tabs`, in a box: Tab goes through all that is inside before it goes on, and the numbers inside only
  count there.
- `skips_tab`: only a click and `ask_focus` give it the focus.

To move it from the code:

- `context.ask_focus(key)`, for an element of this view;
- `context.ask_focus_of(entity, key)`, for an element of another one.

What gets the focus so is also scrolled to where it can be seen, as with Tab, in everything that scrolls around
it. In a text that is being written, it is the caret that is seen.

The key is `gpuzi.TextField.key` for a field, and `gpuzi.controls_key` for the other controls.

## Every key, the wheel and the pointer

For a game, a map or a chart, an element can hear more than clicks and shortcuts. These are fields of its
`keys`, and the element needs a `key`:

<!-- from examples/guide/stage.zig -->
```zig
    /// Down and up, also when the window loses the focus while the key is held.
    pub fn strike(stage: *Stage, context: *Context, struck: gpuzi.Struck) void {
        if (!struck.is("right") or struck.what == .repeat) return;
        stage.state.is_walking = struck.what == .press;
        context.notify();
    }

    pub fn wheel(stage: *Stage, context: *Context, wheeled: gpuzi.Wheeled) void {
        if (context.modifiers().ctrl) {
            const zoom = stage.state.zoom * @exp(-wheeled.y / 200);
            stage.state.zoom = std.math.clamp(zoom, 0.25, 4);
        } else {
            stage.state.x += wheeled.x;
            stage.state.y += wheeled.y;
        }
        context.notify();
    }

    pub fn move(stage: *Stage, context: *Context, moved: gpuzi.Moved) void {
        stage.state.line = moved.fraction_x();
        context.notify();
    }
```

- `on_key` hears each key that goes down, that is held and that goes up, while the focus is on the element or
  inside it. It only hears: a shortcut runs anyway, and what is written goes to `on_text`. Who hears a key go
  down always hears it go up. `struck.place` is the same number wherever a layout puts the letters.
- `on_wheel` takes the wheel. What scrolls inside goes first while it can move, and nothing around does. With
  `.wheel_modifiers = .{ .ctrl = true }` it takes only the wheel with ctrl, and the rest scrolls as always.
  Without saying it, it takes the wheel with no key held, and with `null` it takes both.
- `on_move` hears each move of the pointer. `on_inside` says when it left.
- `on_pinch` hears two fingers that open or close on a touchpad. Who hears them begin hears them to the end.
- `on_swipe` hears two fingers that slide to a side on a touchpad, for what opens from a side and follows them. Who
  hears them begin hears them to the end, which says how fast they let it go. What scrolls that way under the pointer
  goes first if it can move when they begin, and up and down scrolls as always. Only Wayland and a Mac say when the
  fingers go up, so give what it does another way too: a button and a shortcut.
- `on_push` hears how hard the trackpad of a Mac is pressed, and when it gets to the second click, which is
  `.deep`. After that, letting go is no click. Nothing else says it, so give what it does another way too.

## Menus

The entries are a constant list. Each one has a number that says what was chosen, and an enum is the easy way
to have them:

<!-- from examples/guide/menus.zig -->
```zig
const Choice = enum(u32) { open, rename, delete, copy_name, copy_path, restore };

const entries = [_]gpuzi.MenuEntry{
    item("Open", .open),
    item("Rename", .rename),
    .{ .submenu = .{ .label = "Copy", .entries = &.{
        item("Its name", .copy_name),
        item("Its path", .copy_path),
    } } },
    .separator,
    item("Delete", .delete),
};
```

`MenuButton` is a button with a menu under it. `ContextMenu` goes around a view, and opens with the right
button or with the key for the menu. `Tooltip` goes around a view too, so they can be put one inside of the
other:

<!-- from examples/guide/menus.zig -->
```zig
fn show_page(ui: *gpuzi.Ui) !void {
    const file = try ui.create(File, .{});
    const tooltip = try ui.create(gpuzi.Tooltip, .{
        .data = .{ .content = file.view(), .text = "Press the right button" },
    });
    const around = try ui.create(gpuzi.ContextMenu, .{
        .data = .{ .content = tooltip.view(), .menu = .{ .entries = &entries } },
    });
    const menu = try ui.create(gpuzi.MenuButton, .{
        .data = .{ .label = "File", .menu = .{ .entries = &entries } },
    });
    const page = try ui.create(Page, .{ .state = .{ .menu = menu, .file = around } });
    // The menu keeps a choice as a number, and the function takes the enum.
    const on_choose = page.on(.choose).by_number();
    var menu_lease = ui.lease(menu).?;
    defer menu_lease.release();
    menu_lease.value.state.on_choose = on_choose;
    var around_lease = ui.lease(around).?;
    defer around_lease.release();
    around_lease.value.state.on_choose = on_choose;
    around_lease.value.state.on_open = page.on(.choose_entries);
    ui.show(page);
}
```

<!-- from examples/guide/menus.zig -->
```zig
/// Both menus say here what was chosen.
pub fn choose(page: *Page, context: *Context, choice: Choice) void {
    page.state.last = choice;
    if (choice == .delete) page.ask(context);
    if (choice == .restore) page.state.is_deleted = false;
    context.notify();
}
```

The entries may be others each time. A `ContextMenu` tells its `on_open` that the right button was pressed, right
before it opens, and shows the entries that it has after that. A menu without entries does not open:

<!-- from examples/guide/menus.zig -->
```zig
/// The right button was pressed, and the menu of the file is about to open.
pub fn choose_entries(page: *Page, context: *Context) void {
    var file = context.lease(page.state.file).?;
    defer file.release();
    file.value.data.menu.entries = if (page.state.is_deleted) &entries_gone else &entries;
}
```

A menu has up to 64 entries, counting the lines between them, and what comes after is left out with a warning. One
that is taller than its `height_max`, which is 640 without saying it, scrolls.

Around a list, `state.y` of the menu says how far down from its top the press was, and so which row it was. The key
for the menu does not tell `on_open`: write the entries too when another row is chosen.

A `Tooltip` goes away when the pointer leaves what it is about. With `.stays = true` the pointer can go to it,
and it stays while it is there. With `.view` it shows that view and not a text, such as one with a link.

`MenuEntry.Item.shortcut` is only a text at the right of the entry. The shortcut itself goes in
`Ui.Options.shortcuts`.

## A popup of your own

Everything that floats over the window is a view, in an element with `.floats = true`:

<!-- from examples/guide/menus.zig -->
```zig
if (page.state.question) |question| try builder.leaf(.{
    .view = question.view(),
    .floats = true,
    .on_click = context.on(.dismiss),
    .style = .{
        .position = .absolute,
        .inset = .{ .left = .{ .points = 200 }, .top = .{ .points = 120 } },
    },
});
```

Its place counts from the element that it is in. `on_click` runs with a press outside of it. On the desktop it
is a popup, so it may go past the edge of the window. In a test it is drawn inside of the window.

The view is made when it opens and destroyed when it closes:

<!-- from examples/guide/menus.zig -->
```zig
fn ask(page: *Page, context: *Context) void {
    if (page.state.question != null) return;
    // The list has room for one, and there is none now.
    page.state.question = context.create(Question, .{
        .state = .{ .on_yes = context.on(.delete) },
    }) catch unreachable;
}
```

<!-- from examples/guide/menus.zig -->
```zig
/// A press outside of the question.
pub fn dismiss(page: *Page, context: *Context) void {
    const question = page.state.question orelse return;
    page.state.question = null;
    _ = context.destroy(question);
    context.notify();
}
```

## A dialog

A `Dialog` is a question or a small form that has to be answered before anything else in the window. It shows a
view of yours under a title, and you create it to open it:

<!-- from examples/guide/dialog.zig -->
```zig
pub fn ask(page: *Page, context: *Context) void {
    if (page.state.dialog != null) return;
    // The list has room for one, and there is none now.
    page.state.dialog = context.create(gpuzi.Dialog, .{
        .state = .{ .on_close = context.on(.close) },
        .data = .{ .title = "Delete it?", .content = page.state.question.view() },
    }) catch unreachable;
    context.notify();
}

/// Escape, or the button that says no.
pub fn close(page: *Page, context: *Context) void {
    const dialog = page.state.dialog orelse return;
    page.state.dialog = null;
    _ = context.destroy(dialog);
    context.notify();
}
```

It goes last in the view of the window, in an element that covers all of it:

<!-- from examples/guide/dialog.zig -->
```zig
if (page.state.dialog) |dialog| try builder.leaf(.{
    .view = dialog.view(),
    .style = gpuzi.Dialog.over,
});
```

While it is there the pointer, the wheel, the keys and the shortcuts do nothing in the rest of the window, not
even the ones of the whole app, such as the one that quits. Tab goes around inside, and a screen reader does not
come to what is behind. The first control inside has the focus when it opens, or the one that you ask for with
`context.ask_focus_of`. When it closes, the focus goes back to where it was.

`on_close` hears escape, and with `.closes_outside = true` a click out of the dialog too. Closing it is up to you:
without `on_close` it stays until something inside closes it. A `Select`, a menu or a tooltip works inside, and
one dialog may open over another, up to four.

For one of your own, `Keys.is_modal` is what does this, in any element with a key.

A second window is another way: [windows.zig](../../examples/windows.zig) opens one with
`context.open_window(.of(1), …)`. A `gpuzi.WindowIndex` says which one it is, and `.main` is the first.

A window closes when the person says so, and the first one ends the app. An app with something that is not
saved hears it first with `ui.hear_close(.main, view.on(.decide))`. Then the window stays, and the app may ask,
save, and close it with `context.close_window(.main)`. `ui.hear_closed` is told afterwards, for a window that is
not the first one.

When the person decides to stay, say `context.keep_window(.main)`. On a Mac the end of the session, or the Quit of
the Dock, waits until the app answers, and this tells it that the person cancelled. On Linux nobody waits.

An app that goes on without a window hides it instead, with an icon to find it again: see [outside.md](outside.md).

`context.ask_window(.ask_attention)` shows that something waits in a window that the person is not in. How, the
desktop says: a color in its bar, or an icon that jumps.

`context.ask_window(.{ .stay_awake = true })` keeps the screen from going dark while nobody touches anything,
for a video or a page that is read from far away. Say `false` when it is over. It ends with the window too.

`context.ask_window(.{ .icon = .{ .name = "folder" } })` gives the window an icon of its own, for the desktops
that show one for each window. It may also be some pixels, with `.{ .pixels = .{ .side = 64, .bytes = rgba } }`,
and `.app` brings back the one of the app. A Mac shows the pixels in the Dock while the window is minimized.

## Several windows

An app has up to 16 windows, and says how many in `Ui.Options.windows`. It opens each one with a view, from a
handler. On Linux any of them may be a part of the desktop, as a bar is:

<!-- from examples/guide/windows.zig -->
```zig
/// A part of the desktop, where Linux has them.
pub fn open_panel(page: *Page, context: *Context) void {
    if (page.state.is_open) return;
    page.state.is_open = true;
    context.open_window(panel_window, page.state.sign, .{
        .title = "Panel",
        .size = .{ .width = 400, .height = 40 },
        .linux = .{ .layer = panel(40) },
    });
}
```

`context.ask_window_in` asks something of another window, and `context.ask_window` of the one of the view. A
panel may change its place, its size and what it reserves while it is open:

<!-- from examples/guide/windows.zig -->
```zig
/// Its place, how much it takes from the windows, and all that a layer says.
pub fn change_panel(page: *Page, context: *Context) void {
    if (!page.state.is_open) return;
    page.state.is_tall = !page.state.is_tall;
    const height: u32 = if (page.state.is_tall) 80 else 40;
    context.ask_window_in(panel_window, .{ .layer = panel(height) });
}
```

`.size` gives a window another size. The desktop decides instead while it is maximized or in full screen, and the
window has yours when it goes back.

What has `takes_input = false` is only to look at, and the clicks go to what is behind. Hyprland does so with
panels only: a window of the usual ones takes them there anyway.

<!-- from examples/guide/windows.zig -->
```zig
/// The clicks on it go to what is behind.
pub fn open_sign(page: *Page, context: *Context) void {
    const size: gpuzi.Size = .{ .width = 240, .height = 80 };
    const over_all: gpuzi.linux.Layer = .{ .depth = .overlay, .size = size };
    context.open_window(sign_window, page.state.sign, .{
        .title = "Sign",
        .size = size,
        .title_bar = .app,
        .takes_input = false,
        .linux = .{ .layer = if (builtin.os.tag == .linux) over_all else null },
    });
}
```

## For who does not see it

Every app can be read by a screen reader: Orca on Linux and VoiceOver on a Mac. The controls of gpuzi say by
themselves what they are. A text is read as it is, and what has an `on_click` is a button with the texts inside
as its name. For the rest there is `builder.say`, right after `open` or `leaf`:

<!-- from examples/guide/heard.zig -->
```zig
    /// Only drawn, so without `say` nobody would know that it is there.
    fn add_stars(page: *const Page, context: *const Context, builder: *gpuzi.Builder) !void {
        const stars = page.state.stars;
        var room: [32]u8 = undefined;
        const words = "{d} of {d} stars";
        const said = std.fmt.bufPrint(&room, words, .{ stars, stars_max }) catch unreachable;
        try builder.open(.{ .style = .{ .direction = .row, .gap = 4 } });
        try builder.say(.{
            .role = .slider,
            .name = "How good it was",
            .value = .{
                .now = @floatFromInt(stars),
                .max = stars_max,
                .step = 1,
                .text = said,
                .on_set = context.on(.put_stars),
            },
        });
        for (0..stars_max) |star| try builder.leaf(.{
            .style = .{ .width = .{ .points = 16 }, .height = .{ .points = 16 } },
            .radius = 8,
            .fill = if (star < stars) theme.accent else theme.surface,
        });
        builder.close();
    }
```

`on_set` is for who changes it by voice, or with the gestures of a reader. It gets any number, so it has to be
put between the ends. `text` is what is said in place of the number.

Of what is in a table or a tree, say which place it has, because only what is seen is described:

<!-- from examples/guide/heard.zig -->
```zig
    fn add_table(builder: *gpuzi.Builder) !void {
        try builder.open(.{});
        try builder.say(.{
            .role = .table,
            .name = "Fruit",
            .cells = .{ .rows = rows.len, .columns = 2 },
        });
        for (rows, 0..) |row, index| {
            const number: u32 = @intCast(index);
            var room: [16]u8 = undefined;
            const count = std.fmt.bufPrint(&room, "{d}", .{row.count}) catch unreachable;
            try builder.open(.{ .style = .{ .direction = .row, .gap = 12 } });
            try builder.say(.{ .role = .table_row });
            try builder.leaf(.{ .text = .{ .bytes = row.name, .style = theme.text } });
            try builder.say(.{ .role = .row_header, .cell = .{ .row = number, .column = 0 } });
            try builder.leaf(.{ .text = .{ .bytes = count, .style = theme.text } });
            try builder.say(.{ .role = .cell, .cell = .{ .row = number, .column = 1 } });
            builder.close();
        }
        builder.close();
    }
```

| Field | What it is for |
| --- | --- |
| `description` | What else there is to know. It is said last |
| `shortcut` | The keys that do the same. It only tells them: `Keys` is what hears them |
| `states` | Chosen, open, half checked, busy, required, wrong, only to be read |
| `row`, `cell`, `cells`, `level` | Which one of how many, and how deep. People hear them from 1 |
| `id` | A name that never changes, for programs that test an app from outside |

An `.alert` is said at once when its text changes, and a `.status` when the reader has nothing else to say. So a
status is for "Saved", and not for a clock. Each field of a form may have its own alert, up to 32 in a window, and
one that did not change is not said again when another one comes or goes.
