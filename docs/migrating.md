# Moving an app to a newer gpuzi

Each version that breaks something has its part here [R7]. Compile, and look for the name that is missing.

## From 0.9.0 to the next one

What an app may notice:

- A recording made with 0.9.0 is not read any more, because the format has one more thing that the desktop says
  and how two fingers begin and end. Make it again.
- `testing.Input` has `.slid` too, so a `switch` over all of it needs one more case.
- The first key of a shortcut of two that does nothing alone no longer gives up after one second, and the key after it is
  not written when it goes with none.
- A frame that shows what is on the screen already is not sent. In a test, `HeadlessApp.frame_count` counts the ones
  that are, and `same_count` the others.
- An absolute element without `inset` at the left nor at the right takes the width from where it starts to the edge of
  its parent, and not all of the parent. One with a long text in a parent with padding is narrower by that padding.
- An empty `TextField` or `TextArea` without a placeholder is one line taller, as it is with a letter, and so is a
  `Select` with nothing chosen.
- An element with an `aspect` and a text or other elements inside is as large as they need, when that is more than its
  shape. Before, they went out of it. With `min_height = .{ .points = 0 }`, or `min_width` when it is the width that
  follows, it is as before. An image keeps its shape, and so does what clips or scrolls. And a row no longer shrinks
  a width that follows a height, unless `min_width` says so.
- A font that only has pictures in black and white, as Terminus in its `.otb`, is not in `list_font_families`, and
  the next one that has the letters is used in its place. `Ui.init` refuses it with `error.BadFont` when the app
  brings it.
- In Linux, `app.run` waits for the desktop to take what the app asked for right before it ended, one second at most.
  In a test, that is only when the app closes its first window, and not when the script ends.
- A screen reader says every `.alert` and `.status` of a window that changes, and not only the last one of each.
- A font that comes with the app and has all its weights in one file is drawn with the `weight` of its family, which is
  400 when the app says none. Before, it was drawn as the file is without choosing, whatever the app said. When that is
  another weight, as 100, and it is the one that the app wants, it has to say so.
- With a layout without Latin letters, a shortcut of an app now has the Latin letter also on Windows and on a Mac, as
  on Linux. One that was bound to a letter of Russian or of Greek is not heard there any more.
- What hears `on_drag` or `on_pinch` hears `.cancel` when the button or the fingers go up after its element went away.
  Before, it heard nothing. `on_push` and `on_key` hear their end then too.
- In X11, on Windows and in full screen on a Mac, a `.size` that the app asks for while its window is as large as the
  screen is no longer lost: the window has it when it goes back.
- On a Mac, a window with `is_dialog` moves with the first one, and is not one of its tabs.
- On Windows, `reduces_motion`, `text_scale` and `saves_power` of the context say what the person chose, and
  `ui.hear_sleep` is told. The last two need `.hears_power = true`, as on the other systems.
- In a `TextArea`, Home and End go to the ends of the row that is seen, and not of the whole line, also with Shift. So do
  command and the arrows on a Mac, where command and Backspace takes away up to the start of the row. The new
  `.row_start`, `.row_end`, `.select_row_start`, `.select_row_end` and `.delete_row_start` of `TextAction` do it, and a
  `switch` over it needs five more cases. `.start`, `.end` and the others mean the ends of the line, as before. An app
  with a list of its own for the keys has the line until it binds them to the new ones.
- `low.Wish` has `.same`, for a view of `low` whose `Frame.may_be_same` is set. A `switch` over it needs one more case.

## From 0.8.0 to 0.9.0

Nothing has another name. What an app has to change:

- `ScreenNews.video` is a `VideoIndex`, as `stop_screen` and `Image.video` take it. Take away the `@intCast`.
- What `testing.Person` does may give `error.OutOfMemory`, which a `switch` over its errors has to name.
- `person.clicks` gives `error.NotSeen` for what a person could not press: something that is cut, scrolled away or
  under something else. Scroll to it first in the test, or press what covers it.
- `context.lease` gives null for an entity whose `before_destroy` is running, and what is sent to it is answered
  as if it were gone. It may still be read.
- `add_bundle` refuses a `;` in `category`, which is only one, and a `.deb` for a program whose name does not
  start with a letter or a digit.
- A kind of file that only the app has says `.is_own = true` in `add_bundle`. Without it, the packages for Linux
  only say that the app opens it, and no longer how its files end nor what they are called.
- A photo that no limit of `images` would have room for gives `error.Unsupported`, and not `error.ImagesFull`.

What an app may notice:

- A family that the computer does not have is said in the log, with the font that is used in its place.
- `add_bundle` puts `share/doc/NAME/copyright` in the packages for Linux, or `Contents/Resources/Licenses.txt` on
  a Mac, and `share/mime/packages/ID.xml` when the app opens files.
- In Windows, an app with `Ui.hear_close` for its first window is asked when the session of the person ends, and
  the session waits for it. `context.keep_window` says no.
- A `Dialog` scrolls when its window is too low for it, so it takes one more node of `limits.nodes`, and one of the
  boxes that scroll.
- `ImageApp.draw` hears the timers, and `ImageApp.Image` has `colors`, which `to_png` writes in the file.
- A log says once when the drawings that are seen at once have more shapes than `shapes_max` of `drawings`.
- A click has to end on the element where it started, and not on another one with the same handler.
- The end of a `Slider` is a step too, when the last one does not fit whole.
- A dialog in Windows has the size that it opened with, as in the other systems.
- A test finds a thing by all of its name, however long.
- An SVG whose first tag has `transform` or `display="none"` is drawn as it says, and before that was passed over.
- In X11 and in Windows the first window comes to the screen when the app starts to wait for what happens, and not
  while it is made. One that is hidden before that is never seen.
- The moments of the inspector take up to 4 MiB more, only once their room is full.

## From 0.7.0 to 0.8.0

Everything that 0.7.0 had is there with the same name, except `Menu.state.child_at`. What an app has to change:

- `context.told_links()` gives a `Link` each time, and not the bytes of one: `.file` has the whole path, ready to
  use, and `.link` anything else as it was written. Take away what the app did with `file://` and with `%20`.

What an app may notice:

- `Ui.shortcuts` is in the store now. It was never for apps: they have `ui.set_shortcuts` and
  `context.set_shortcuts` ([ADR 0123](adr/0123-shortcuts-that-a-person-writes.md)).
- `WindowCommand` has `.size`, `.takes_input`, `.layer`, `.icon`, `.backdrop` and `.display` too, which a
  `switch` without `else` has to name ([ADR 0124](adr/0124-windows-of-any-kind.md),
  [ADR 0127](adr/0127-the-icon-and-the-pace-of-a-window.md),
  [ADR 0128](adr/0128-the-screen-and-the-backdrop-of-a-window.md)).
- `testing.Input` has `.pushed` too. A recording made with 0.7.0 is not read any more, because the format has
  another version ([ADR 0129](adr/0129-how-hard-a-trackpad-is-pressed.md),
  [ADR 0139](adr/0139-an-app-without-a-window.md)).
- An app reads BMP, TIFF, ICO, CUR, PBM, PGM, PPM and PAM files too, which were `error.NotAnImage`, and
  `photo.Header.kind` names them ([ADR 0125](adr/0125-more-kinds-of-images.md)).
- `low.PrimitiveKind` has `.pattern` and `.video`, which a `switch` without `else` has to name
  ([ADR 0126](adr/0126-springs-patterns-and-poses.md), [ADR 0130](adr/0130-videos.md)).
- `Ui.Options` and `low.View` have `colors`. An app that says nothing about them is painted as before
  ([ADR 0132](adr/0132-colors-of-display-p3.md)).
- `low.DesktopNews` has `.screen`, `.tray` and `.global_shortcut`, which a `switch` without `else` has to name
  ([ADR 0133](adr/0133-the-screen-of-others.md), [ADR 0139](adr/0139-an-app-without-a-window.md)).
- A link, a change between light and dark, and that the computer sleeps are heard in the window with the focus.
  Before, it was the one with the last input. The same is so for a timer, a channel and the time of day:
  `ask_window` there is for the window with the focus. To ask another one, use `ask_window_in`.
- The files that a person chose in a window that closed are heard in the first one, also when another window
  opened in its place.
- When a window closes, or another app starts with the same `Ui`, the keys and the modifiers that were held are
  heard as let go.
- Without Wayland but with X11 an app opens there, where before it was `error.NoDesktop`. X11 is being tried
  ([ADR 0134](adr/0134-x11.md)).
- `ImageApp.init` has `error.ImageTooLarge`, where before the app ended, and `ImageApp.draw` has
  `error.InWindow`, for a `Ui` whose app runs at that moment ([guide](guide/images.md)).
- `gpuzi.testing.Person` is what `person.zig` of the examples was. A copy of it goes on working.
- A handler that asks for more things of the windows than there is room for ends the app with a message that
  says so. The pixels of an icon count as given when `ask_window` returns.
- `Dragged.What` has `.cancel`, for a drag that the system took away, which a `switch` without `else` has to name.
  Do there what `.release` does, or put back what the drag changed. After a drag, what is around it is not
  clicked any more ([ADR 0116](adr/0116-every-key-the-wheel-and-the-pointer.md)).
- `Action.nothing` is in `context.shortcuts()` for each line of the person such as `ctrl+z -`, and takes a place
  of `shortcuts_max` ([ADR 0123](adr/0123-shortcuts-that-a-person-writes.md)).
- A `Slider` does not move when its knob is taken. A `Slider`, a `RadioGroup` and a closed `Select` let escape go
  to what is around them. A menu without entries does not open, and one taller than 640 scrolls.
- `Menu.state.child` has the open submenu and `at`, its entry, together. `child_at` is gone.
- `ContextMenu.on_open` is told before the menu opens, also when it has no entries. `Select.set_options` changes
  the options of one that may be open.
- The other windows have as much room for letters as the first one, which is 3 MiB more of the graphics card for
  each. `App.Options.other_glyphs` says how much ([ADR 0016](adr/0016-glyph-atlases.md)).
- The alpha of `background` does not count in a window that is solid, as its documentation said.
- On a Mac, `show_video` gives `Unsupported` for a `CVPixelBuffer` whose rows the graphics card cannot read.
  Before, the app ended or another picture was seen.
- Some files that are small and take long are refused now: a TIFF that repeats its pieces many times or has very
  large tiles, and a drawing with a long sheet of styles, very thin dashes or tens of thousands of points in one
  line.
- The log has new warnings: letters that do not fit in the atlas, a letter that is too large, and a frame of a
  video that is larger than the images of the graphics card.
- A list with `reverse` in its style stops the app with a message. Before, it showed a hole. For a chat there is
  `.stays = .at_its_end` ([guide](guide/lists.md)).
- A window whose side is zero stops the app in `HeadlessApp` too, as it already did on a desktop.
- Every window has popups on Wayland and on X11, and not only the first one. They close with it
  ([ADR 0041](adr/0041-several-windows-share-one-connection-and-one-store.md)).
- A debug build says in the log when two elements of a view have the same `key` and the focus, or a list, may find
  the wrong one.
- `Ui.hear_links` is told on Linux too, in an app that calls `Ui.give_to_first`
  ([ADR 0138](adr/0138-one-process-of-an-app.md)).
- `add_bundle` also makes a `.deb`, an AppImage and an app that opens in every Mac, for whoever asks for them in
  `Bundle`. What it made before is the same, but for the oldest macOS, which is now the one that the program was
  compiled for. For other Macs, the dependency of gpuzi takes `.own_libraries = true`
  ([guide](guide/packing.md), [ADR 0143](adr/0143-an-app-goes-to-any-mac-and-any-linux.md)).
- `context.paint_window` makes a picture of an open window. An app that kept another `Ui` with a copy of its state
  for that may leave it out ([ADR 0142](adr/0142-a-window-paints-itself-into-a-picture.md)).
- `low.Wish` has `.incomplete`, for a frame whose letters or images did not arrive yet. The next one does not wait
  for the pace. A `switch` without `else` has to name it.
- `low.View.changed` returns 16 bits and not 8, because an app may have 16 windows.
- An app compiles for Windows too, where before it did not. It is being tried, and was only run in wine
  ([ADR 0141](adr/0141-windows.md)).

What is new has its place in the [guide](guide/README.md), and its reasons in the ADRs from 0122 to 0143.

## From 0.6.0 to 0.7.0

This may not compile, in an app that names the errors of `App.init` or `App.run`
([ADR 0121](adr/0121-the-errors-of-an-app-have-names-of-gpuzi.md)):

| Before | Now |
| --- | --- |
| `error.ConnectFailed`, `error.CompositorMissing`, `error.XdgShellMissing` | `error.NoDesktop` |
| `error.SurfaceClosed`, `error.CompositorDoesNotAnswer` | `error.WindowRefused` |
| `error.VulkanMissing`, `error.NoSuitableDevice` and the other names of Vulkan | `error.NoGraphics` |
| `error.SurfaceLostKHR` | `error.DeviceLost` |
| `error.OutOfHostMemory` | `error.OutOfMemory` |

Everything else that 0.6.0 had is there with the same name. What an app may notice:

- The warnings of gpuzi have the scope `gpuzi`: `warning(gpuzi): …` and not `warning: …`. A test that compares
  the whole line has to change, and `log_scope_levels` can choose them now ([guide](guide/tools.md)).
- On Wayland, what floats without anything to press, such as a tooltip, lets the pointer through to what is
  behind it ([ADR 0119](adr/0119-a-popup-lets-the-pointer-through.md)). Who draws floats without a `Ui` says it
  with `low.FloatBox.takes_input`, which is true unless the app says so.
- `ask_focus` scrolls to what gets the focus ([ADR 0120](adr/0120-what-is-asked-to-have-the-focus-is-seen.md)).
- `reveal_row`, in a list with rows of any height, counts among the rows that the function leaves, and not among
  the ones that there were. An app that corrected the number by itself has to stop.
- In an element that scrolls, what is centered or at the end and does not fit starts at its start, on every
  axis that scrolls.
- `Ui.Options.fonts.limits.fonts.kept_size` is how much is remembered of the glyphs of texts that left the
  screen, 1 MiB by default ([ADR 0117](adr/0117-what-harfbuzz-answered-is-kept.md)).
- An SVG with a tag of thousands of attributes that is used again and again is refused with `TooLarge`.
- The package no longer makes the examples and checks of gpuzi inside the build of an app.

The reasons are in the ADRs from 0117 to 0121.

## From 0.5.0 to 0.6.0

Everything that 0.5.0 had is there with the same name. Only this may not compile:

| Before | Now |
| --- | --- |
| A `switch` without `else` over every value of `gpuzi.Role`, `gpuzi.Align`, `gpuzi.PointerShape` or `gpuzi.WindowCommand` | They have new values. Add an `else`, or the ones that are missing |
| The same in a test, over `testing.Input`, `testing.DesktopNews`, `testing.PrimitiveKind` or `testing.Asked.What` | The same |

What an app may notice:

- A recording that was made with 0.5.0 is not read any more. Make it again
  ([ADR 0109](adr/0109-keys-in-order-and-fingers.md)).
- On a Mac, VoiceOver reads the app, unless `sources.voice` is null
  ([ADR 0114](adr/0114-voiceover-and-more-to-say.md)).

What is new has its place in the [guide](guide/README.md), and its reasons in the ADRs from 0107 to 0116.

## From 0.4.0 to 0.5.0

Nothing has to change: everything that 0.4.0 had is there with the same name. What an app may notice:

- A menu, a tooltip or a select goes on being drawn after its first four images. In 0.4.0 it stopped, so an app
  with 0.4.0 should move ([ADR 0101](adr/0101-an-image-is-asked-for-with-a-short-wait.md)).
- A step of the wheel of a mouse moves three lines, as in other systems. Before, it moved one.
- A view that reads the focus, its window or the place of a list is described again when that changes.

## From 0.3.0 to 0.4.0

A window and a channel each have a type of their own, so that one is never taken for the other.

| Before | Now |
| --- | --- |
| A `switch` over every value of `gpuzi.TextAction` | It also needs `.delete_start` and `.delete_end` |
| A `switch` over the errors of `App.run` that names `error.AcquireTimeout`, `error.GpuTimeout` or `error.PresentTimeout` | They are gone. The app goes on, and what does not come back is `error.DeviceLost` |
| `context.open_window(1, …)`, and every other function that takes a window | `context.open_window(.of(1), …)`, and `.main` for the first one |
| `ui.listen(0, …)`, and every other function that takes a channel | `ui.listen(.of(0), …)` |
| `const events = 0;` for a channel, or `u8` for a window or a channel that is kept | `const events: gpuzi.ChannelIndex = .of(0);`, and `gpuzi.WindowIndex` for a window |

- They delete up to the start or the end of the line. Only the usual keys of macOS ask for them.
- `.index()` of a window or a channel gives its number, for an array of the app. The reasons are in
  [ADR 0096](adr/0096-a-window-is-no-channel.md).
- `testing.HeadlessApp` gives the app no more room than its own `limits.primitives`, as a window does. A test of
  an app with a small limit may see now what its users saw: something is left out.
- The element that has `TextArea.key` covers the space around the text too, so its bounds are larger.
- `ui.hear_closed` also hears of a window that could not open.
- An SVG whose style sheet asks for something that is not understood, such as `rect:not(.b)`, is refused when that
  changes the drawing. Before, it was drawn in other colors.

## From 0.2.0 to 0.3.0

The GPU opens while the first view is drawn, so what fails there is heard later. The reasons are in
[ADR 0083](adr/0083-the-device-opens-while-the-first-view-is-drawn.md).

| Before | Now |
| --- | --- |
| `App.init` gives the errors of Vulkan, such as `error.VulkanMissing` or `error.NoSuitableDevice` | `App.run` gives them |

- An app that writes only `try` before both has nothing to change.

## From 0.1.0 to 0.2.0

What only one system has gets a place of its own, so that Windows and macOS can come later without breaking an
app. The reasons are in [ADR 0082](adr/0082-what-is-of-one-system-has-its-own-place.md).

| Before | Now |
| --- | --- |
| `.layer = .{ … }`, in `App.Options` | `.linux = .{ .layer = .{ … } }` |
| `gpuzi.Layer` | `gpuzi.linux.Layer` |
| `.validation = true, .complaints = &count` | `.vulkan = .{ .validation = true, .complaints = &count }` |
| `.loader = …` | `.vulkan = .{ .loader = … }` |
| `ui.open_channel_pair(…)` gives a `std.c.fd_t` | It gives a `gpuzi.ChannelEnd` |
| `std.c.send(end, bytes.ptr, bytes.len, std.c.MSG.NOSIGNAL)` | `end.send(bytes)`, which is false when nobody listens |
| The same with `std.c.MSG.DONTWAIT` | `end.send_or_drop(bytes)` |
| `std.c.close(end)` | `end.close()` |
| `error.NoFontconfig` | `error.FontsUnavailable` |
| `WindowCommand.raise` | Nothing: a notice that is pressed raises its window by itself |
| `.address` and `.readers`, in `sources.desktop` and `sources.voice` | `.session_bus` and `.readers_bus`, in `sources.linux` |

- In a test, `.key = .any` is a key when it does not matter which one.
- `"primary+s"` in a shortcut is the usual key of the system: ctrl on Linux.
- `gpuzi.ChannelEnd.pair()` gives two ends that are joined, to test what a thread says.
- `low.Opener` has one more function, `raise`.

## From 0.0.0 to 0.1.0

This version fixes the names and the types of the interface before anybody else uses them. Everything breaks
at once, so that it does not break a little each time. The reasons are in
[ADR 0075](adr/0075-the-interface-that-apps-see.md).

### The start of an app

| Before | Now |
| --- | --- |
| `ui.store.create(T, value)` | `ui.create(T, value)` |
| `ui.store.lease(entity)` | `ui.lease(entity)` |
| `ui.store.read(entity)` | `ui.read(entity)` |
| `ui.store.destroy(entity)` | `ui.destroy(entity)` |
| `ui.store.ask_focus(entity, key)` | `ui.ask_focus(entity, key)` |
| `ui.sources.channels.open_pair(channel, framing)` | `ui.open_channel_pair(channel, framing)` |
| `&ui.sources.channels` | `ui.channels()` |
| `ui.read(window)`, as a screen reader | `ui.reading(window)` |
| `app.init(gpa, options)` and `app.run(ui.view())` | `app.init(gpa, options, ui.view())` and `app.run()` |
| `App.Options.windows` | Nothing: the `Ui` knows it |
| `App.Options.limits.primitives_max` | `Ui.Options.limits.primitives` |

The fields of `Ui` are now behind `ui.inner`, which is not for apps.

### Who hears what

A place that gives something says so in its type. A function that takes something else does not compile
there.

| Before | Now |
| --- | --- |
| `context.on_text(.name)`, `on_point`, `on_drag`, `on_press` | `context.on(.name)` |
| `ui.tell_closed(window, entity, .name)` | `ui.hear_closed(window, entity.on(.name))` |
| `ui.listen(channel, entity, .name)` | `ui.listen(channel, entity.on(.name))` |
| `ui.tell_time(entity, .name)` | `ui.hear_time(entity.on(.name))` |
| `context.choose_files(asked, .name)` | `context.choose_files(asked, context.on(.name))` |
| `context.show_notice(notice, .name)` | `context.show_notice(notice, context.on(.name))` |
| `gpuzi.Arrival` | `gpuzi.ChannelNews` |
| `hovered.what` | `hovered.tag` |
| `Keys.on_press` | `Keys.on_other_press` |

- Without `Ui.Options.sources.desktop`, asking for files, a link or a notice stops the program. Before, it did
  nothing.

### Controls

| Before | Now |
| --- | --- |
| `enabled` | `is_enabled` |
| `on`, of a check box and a switch | `is_on` |
| `on_change = page.on(.changed)` | The same, and `changed` takes the new value: a `bool`, a `u32` or an `f32` |
| `on_choose = page.on_with(.choose, .open)`, of a menu | `on_choose = page.on(.choose).by_number()` |
| `ContextMenu.on_press` | `ContextMenu.on_open` |
| `.shortcuts = gpuzi.text_shortcuts` | Nothing: they are always there |

- For a function that does not want the value, such as one that hears several controls, write
  `page.on(.changed).ignoring(bool)`.

### Pasting and images

| Before | Now |
| --- | --- |
| `pub fn pasted(page, context)` | `pub fn pasted(page, context, answer: gpuzi.PasteAnswer)` |
| `context.dropped_paths()`, `context.chosen_paths()` | `context.told_paths()` |
| `ui.load_image(bytes)` gives an `Image` | It gives a `LoadedImage`: the `image`, its width and its height |
| `context.load_image(bytes)` gives null | It gives an error that says why |
| `ui.load_pixels(rgba, width, height)` | `ui.load_pixels(.{ .rgba = …, .width = …, .height = … })` |
| `error.NotPng`, `error.NotSvg` | `error.NotAnImage` |

- `context.load_pixels` is new.

### Windows and views

| Before | Now |
| --- | --- |
| `.{ .width = 260, .height = 234 }` in `open_window` | `.{ .size = .{ .width = 260, .height = 234 } }` |
| `.dialog = true` | `.is_dialog = true` |
| `.size_min = .{ 200, 100 }` | `.size_min = .{ .width = 200, .height = 100 }` |
| `context.store.ask_focus(entity, key)` | `context.ask_focus_of(entity, key)` |
| `builder.open_drawing(element, null)` | `builder.open_drawing(element, .{})` |
| `builder.open_drawing(element, .{ 100, 1 })` | `builder.open_drawing(element, .{ .space = .{ 100, 1 } })` |

### Names

- `gpuzi.Options` and `gpuzi.Limits` are `gpuzi.App.Options` and `gpuzi.App.Limits`.
- `gpuzi.Shadow` is the one of an `Element`. The one of a scene is `gpuzi.low.Shadow`.
- What a test needs is in `gpuzi.testing`: `HeadlessApp`, `Moment`, `Input`, `Point`, `MouseButton`, `Key`,
  `KeyPress`, `KeyText`, `Reset`, `stroke`, `Primitive`, `Recording` and `Loaded`.
- What a window without a `Ui` needs is in `gpuzi.low`: `View`, `Frame`, `Wish`, `Reaction`, `Outcome`,
  `Opener`, `InputEvent`, `InputState`, `Scene`, `Rectangle`, `Sources`, `Message`, `Clipboard`,
  `ClipboardAnswer`, `Selection`, `DropNews`, `DropKinds`, `Composed` and `Writing`.
- Every type that an app meets has a name now, such as `gpuzi.Length`, `gpuzi.Align` or `gpuzi.Lease`.

### Added since, without breaking anything

- `context.row_place(key)` says which row of a list is the first one that is seen, how much of it is hidden
  and whether the end is seen. `MeasuredRows.opens_at` takes it back.
- `Paint.hovered_color` is the color that a text and an icon take while the pointer is over them, or over what
  is around them.
- `context.on_point(.name, tag)` says which text was pressed, in `Pointed.tag`. `context.on(.name)` still works,
  with a tag of zero.
- `gpuzi.TextSelection` is what is selected in the texts that are only read.
- `HeadlessApp.copied()` is what was copied, for the tests of an app.
- `ui.hear_color_scheme(entity.on(.name))` tells that the person prefers dark or light, for what keeps colors.
- An entity with `before_destroy(*T, *Context(T)) void` is told right before it is destroyed, to destroy what
  only it knows of. A function with that name that took something else has to be called otherwise.
- `gpuzi.FramePool` has `drawing_sheet`, for a shape of a drawing that is left out because it has too many
  pixels. A `switch` over all of them needs it.
