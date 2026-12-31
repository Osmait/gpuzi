# Limits and errors

## What a limit is

gpuzi reserves its memory when it starts and takes no more later. So everything has a limit that is known
from the start. The ones by default are enough for a normal app. A limit takes no real memory until it is
used.

They are in four places:

| Where | What it limits |
| --- | --- |
| `Ui.Options.entities` | How many entities of each type |
| `Ui.Options.limits` | What a window has at once: elements, texts, letters, shapes, elements that scroll |
| `Ui.Options.images`, `.drawings`, `.sources.channels` | Images, shapes of your own, channels |
| `App.Options.limits` | Events that wait, the size of what is copied, the letters kept drawn |

<!-- from examples/guide/limits.zig -->
```zig
const options: gpuzi.Ui.Options = .{
    .entities = &.{ .of(Page, 1), .of(Note, notes_max) },
    // What one window may have at once. The rest stays as it is by default.
    .limits = .{ .nodes = 1_024, .texts = 256, .glyphs = 16_384, .primitives = 8_192 },
};
```

Each one has a comment in [limits.zig](../../src/core/limits.zig) and in
[runtime.zig](../../src/runtime/runtime.zig). Some cannot be changed: 64 timers, 16 windows, 4 channels, 64
elements inside of each other in one view, 64 actions, 16 columns in a grid and 64 entries in a menu.

A few do not take any number. The program ends at its start with one that they do not take, and says which one it
was. Nothing is rounded in silence.

| Limit | What it takes |
| --- | --- |
| `glyphs` | A multiple of 16, and 16 at least |
| `scrolls` | Up to 65,534. Zero for an app where nothing scrolls |
| `view_depth`, `text_size`, `text_parts`, `drawing_words`, `said`, `hit_areas` | Zero too, for an app that has none |
| The others of `Ui.Options.limits` | 1 at least, also when the app has none |
| `letters_side`, `pictures_side` | A multiple of 8, up to 4,096 |
| `letters_max`, `pictures_max` | From 1 to 65,534 |
| `Ui.Options.windows` | From 1 to 16 |
| `sources.channels` | Up to 4 of them, each one with 16 bytes or more |
| `sources.desktop.global_shortcuts` | Up to 64 |
| `sources.desktop.tray.side_max` | From 1 to 512 |

What an app asks for later is said in the same way. A notice takes up to 8 buttons. A window that the app opens,
closes or asks something of has to be one of those that `Ui.Options.windows` counts, with the first one, so an app
with two of them says 2 there.

To know how much your app uses, open the inspector with Ctrl+Shift+I and press M.

All of it is reserved at the start, and most of it is not used yet. Many systems give pages of 2 MB, and then
they count 2 MB from the first byte that is written in each one. gpuzi asks for small pages in what it reserves
for a window. What your app reserves for itself is yours: if its memory looks too high, look there first.
A program that wants small pages everywhere says it at its start, with `prctl` and `PR_SET_THP_DISABLE`.

Reserve your own large lists with `gpuzi.reserve`, and give them back with `gpuzi.release`. In a `safe` build
`alloc` writes in all that it gives, and what is written takes memory, also when nobody uses it.

## When one is not enough

**Entities, timers and images** give you an error, and you decide:

<!-- from examples/guide/limits.zig -->
```zig
pub fn add(page: *Page, context: *Context) void {
    const state = &page.state;
    context.notify();
    const number = state.count + 1;
    const note = context.create(Note, .{ .state = .{ .number = number } }) catch {
        state.is_full = true;
        return;
    };
    state.notes[state.count] = note;
    state.count += 1;
}
```

**What a view describes** cannot be half drawn. The frame is refused and the window stays as it was.

- In a debug build the program stops, with a message such as
  `view 0 does not fit: it needs 103 nodes and there are 64`. `nodes` is the name of the limit to raise. The
  number is the place of the view in the store, and not its type.
- In other builds the message is a warning, and the program goes on. The next change is tried again.
- An image or a drawing becomes more `primitives` on a screen with a larger scale. One that does not fit there
  is left out, with the same message once, and the rest of the window is shown.
- One shape of a drawing may have more pixels than are worked out at once, such as a dense line in a wide chart
  on a screen with a larger scale. It is left out too, with a message that names `drawing_sheet`. Raise
  `sheet_size` in `Ui.Options.drawings.raster`, and with it `upload_bytes_max`, because the sheet travels whole. A
  line with very many points may need `strips_max` there, and the one of `Ui.Options.drawings`.
- What the shapes of the drawings became is remembered, for 1,024 of them in all the windows together. A chart
  with more, such as one with a color for each of its points, is shown whole, and some of its shapes are worked
  out again for each image. A message says so once: raise `shapes_max` in `Ui.Options.drawings`, and `strips_max`
  when they are large. What has the same color may also be painted at once, as a single shape.
- The new pixels of a frame have `upload_bytes` of the glyphs, and twice as much each time that it is not enough, until
  `upload_bytes_max`. What has no room waits for the next frame. With more than that in every frame some shapes are
  never seen, and a message says so: raise `upload_bytes_max`.
- The shapes of a frame with very many of them are worked out by several threads, `helpers` in `Ui.Options.drawings`.
  Each one takes memory for its work once it helps. With zero there is only the thread of the app.
- A shape that moves by whole pixels is not worked out again, wherever it is. In a map or a graph that somebody moves,
  round the place where it is to whole pixels when that is not seen.

First ask why the view is so large. A few thousand rows belong in a list: see [lists.md](lists.md).

**What is written in a field** past its `bytes_max` is left out.

## Errors while compiling

| Message | What to do |
| --- | --- |
| `gpuzi needs Zig 0.17.1, not …` | Use that version |
| `T.name is not a public function` | Write `pub` before the handler |
| `T.name cannot be a handler…` | It takes `*T` and `*Context(T)`, and one argument at most. It returns `void` |
| `expected type 'A', found 'B'`, in a call of `on_with` | The function takes an argument of the type `A` |
| `… is a pointer, and the state of an entity cannot have any` | Move it to `data`. A slice is one too |
| `T.x is outside state and data` | An entity has only those two fields |
| `T has data and no public deinit that frees it` | Write one, also when it has nothing to free |
| `switch must handle all possibilities`, in `entity_kind.zig` | See below: an error in `describe` |
| `expected type '*T', found '*const T'` | `describe` cannot change the entity. Change it in a handler |

`describe` may fail only with the error of the `builder`. A `try` of anything else, such as `bufPrint`, gives
that message about a `switch`, in a file that is not yours. Use `catch` for it.

## When the program stops

| Message | What to do |
| --- | --- |
| `T is not in the list of entities given to the store` | Add it to the list. See [controls.md](controls.md) |
| `T 0 is already leased…` | Somebody else is changing it. See [model.md](model.md) |
| `T did not close all its elements` | An `open` without its `close` |
| `what takes the focus has no key`, `what hears something has no key` | Give a `key` to that element |
| `a list of T is as tall as its rows…` | Give it a height. See [lists.md](lists.md) |
| `… does not fit: it needs …` | A limit: see above |
| `… cannot be 1000: it takes 16 or more…` | Give that limit a value that it takes: see above |
| `window 1 is not there: …` | Count it in `Ui.Options.windows`, which is 1 when nobody says another |
| `a view has more than 64 elements inside of each other…` | Make a view of its own of what is inside |
| `a grid takes no more than 16 columns…` | Put a grid inside of a cell, or say only the first rows |

## When the app does not start, or ends by itself

`App.init` gives one of `App.InitError`, and `App.run` one of `App.RunError`. The names are the same on every
system, so a `switch` over them needs no `else`. What the desktop or the driver called it is in the log.

| Error | What it means, and what an app can do |
| --- | --- |
| `NoDesktop` | There is no desktop, or neither `WAYLAND_DISPLAY` nor `DISPLAY` is set. Say it in the terminal |
| `WindowRefused` | The desktop closed the window before it was shown, or did not answer. A bar can try again |
| `LayerShellMissing` | The desktop has no bars of programs (`linux.layer`). Open a normal window |
| `OutputMissing` | The screen that `linux.layer` names is not there. Try again later |
| `NoGraphics` | There is no driver for Vulkan or Metal, or it refused something. Say it, and look at the log |
| `DeviceLost` | The GPU was lost and did not come back. Save, and start again |
| `ConnectionLost` | The desktop ended. Save |
| `ClockUnavailable`, `OutOfMemory` | The system has no more to give. Save |

After an error of `run` the entities are still there, so an app can save before `deinit`.

## When nothing happens

- **The window does not change.** The handler did not call `context.notify()`, or it changed an entity that
  another view reads. See [model.md](model.md).
- **A text cannot be seen.** It has no color, so it is black.
- **Tab, a drag or a click goes to another element.** Two of the same view have the same `key`, also when they
  are in different boxes. A debug build says `two elements of T have the key…` in the log.
- **A list does not scroll.** Its height comes from its rows. See [lists.md](lists.md).
- **An image cannot be seen.** Its box has no width or no height.
- **A dialog of files does not open.** `sources.desktop` is missing.
- **A shortcut does nothing.** The element that answers it is not around the one with the focus.
