# gpuzi on macOS: the report of stage 1

2026-12-23, on a MacBook Pro with an M3 Pro, macOS 27.2 and Zig 0.17.1. Branch `macos`.

**gpuzi draws, hears and closes on a Mac, and no public name had to change.** The same `examples/basket.zig` is
for both systems, and `examples/counter.zig`, which was written for Linux, runs without touching a line.

## What it looks like

A counter and a list, after two clicks, the wheel and one more click. Corners, borders, a shadow, letters:

![The basket](pictures/used.png)

The example that already existed, with the fonts of the Mac: Vietnamese, Arabic and an emoji:

![The counter](pictures/letters.png)

Both windows were opened with 480 points of width. This Mac has AeroSpace, which gives every window the size that
it wants, and that is the size in the pictures.

## What works, and how it was seen

| What | How it was seen |
| --- | --- |
| The window opens in front, and closes | `zig build window-check -- DIRECTORY`, in a real window |
| It is sharp | The same check: as many pixels as points by the scale, which is 2 here |
| It follows its size | The same check asks for 640 × 700 and waits for that frame. AeroSpace also changes it |
| The mouse: clicks on a button, on a row, and on a row after scrolling | The same check |
| The wheel moves the list | The same check |
| Keys: up, down, command and backspace, twice | The same check |
| Metal draws the same as Vulkan | `zig build golden -- check tests/golden`: 0 images differ from those of Linux |
| That check notices | With one number of the shader changed, 18 images differ. It was put back |
| Metal is used well | Both checks with `MTL_DEBUG_LAYER=1 MTL_SHADER_VALIDATION=1`: no complaint |
| It sleeps when nothing happens | `basket` used 0.00 s of processor in 8 s with its window open |

The check makes its own events. Clicks and keys go in the queue of the app, as those of AppKit do. The wheel is
given straight to the window, because AppKit finds the window of a wheel with the real pointer, which belongs to
whoever is using the Mac. **No person has used a mouse, a trackpad or a keyboard with it yet.**

`window-check` needs the Mac left alone for some seconds. Of some 50 runs, a few failed at the first click. In the
one that was recorded, the person at the Mac had gone back to another window in that moment (option was down, and the
window lost the focus). Others failed before the check waited for the focus and for a size that rests.
Its last version passed 12 times in a row with the processor busy.

## The checks of gpuzi on a Mac

`zig build ci` was run whole on the Mac. It cannot pass there, but almost all of it does: 4 steps fail, and each
one is about something that a Mac does not have, or that this stage leaves out.

| Step | Why it fails on a Mac |
| --- | --- |
| `portals-check` | The dialogs, notices and links of Linux, by D-Bus |
| `accessibility-check` | AT-SPI, by D-Bus |
| `reload-check` | Loading code again is not done |
| `api` | One line: the type of `App.Vulkan.loader`. All the rest of the public API is the same |

And these are not even built there:

- `tests/faults/`: it takes the place of `libwayland`, `xkbcommon` and the clock of the kernel.
- The tests of the files of Linux: Wayland, Fontconfig, the keymap, `inotify`, Vulkan. In their place run the ones of
  the files of the Mac.
- `tests/golden/flight.zig` and the validation layer of Vulkan.

What passes: the unit tests of all the layers, in debug and safe modes; the simulator, by itself also with 400 seeds
of 1,000 events; all the faults of `tests/faults.zon`; the cases of Taffy and Unicode; the images, the animation, the
text area against its model; the guide, the gallery, the chat, the notes and the inspector, used without a window.

**No limit and no criterion changed.** Some tests did:

- Those that said `ctrl+c`, `ctrl+z` and the like say `primary+c`, which on Linux is the same key.
- On a Mac, one line about the alarm of the clock and one about memory that comes back as zeros are not asked, because
  a Mac does not promise either (`clock_has_alarm` and `gives_zeros` in `src/platform/system.zig`).

## What was not tried

- `zig build ci` on Linux with this branch. **It is the first thing to do there.** From the Mac, only `stdx` and
  `src/simulator/isolation.zig` could be compiled for Linux, and both are right. The files that need the headers of
  Linux were not looked at by any compiler.
- Pulling from an edge of the window with the mouse. The code for it is there (`while_busy`), and it only ran for
  the sizes that AeroSpace and the check asked for, which arrive in another way.
- A trackpad, a screen that is not Retina, two screens, going from one to another, full screen, and minimizing.
- A second window of an app. Its code is there.
- A Mac with an Intel processor, and any macOS before 27.2. It needs macOS 14 for the display link.
- How long a frame takes, and how long the app takes to start.
- The dead keys of a keyboard in Spanish. They are known not to work: see below.

## What does not work, and what it would take

Sizes: *small* is one file and its test, *medium* is a few files, *large* is a stage of its own.

| What | Today | What it would take | Size |
| --- | --- | --- | --- |
| Clipboard | Copying is refused, pasting gets nothing | `NSPasteboard`. It answers at once, so it fits behind `Clipboard` easily. Pictures as PNG too | Small |
| Input methods and dead keys | "´" and then "a" do not make "á" | The view adopts `NSTextInputClient`: nine functions, and the place of the caret, which `tell_writing` already brings. `.composed` exists in the queue | Medium |
| VoiceOver | Hears only the window | Objects of `NSAccessibility` made from `Reading`, which already has all that they need. The AT-SPI side shows how to say what changed | Large |
| Popups | What floats is cut by the edge of the window | A window without a border for each one, child of the first, with its own layer. `Loop` already knows windows with popups | Medium |
| Title bars of the app | The system always draws its own, also when the app asks for `.app` | `fullSizeContentView`, a transparent bar, and room for the three buttons at the left. `move` is `performWindowDragWithEvent:` | Medium |
| System fonts | "sans" is Helvetica Neue. San Francisco is not used, and Chinese gets another font, because PingFang has only outlines that FreeType cannot read (`hvgl`) | To draw those two, the letters have to come from CoreText instead of FreeType, for these fonts only | Medium |
| Dragging files and texts | Nothing | `NSDraggingDestination` in the view, and `NSDraggingSource` | Medium |
| Dialogs of files, links, notices, light or dark | They go by D-Bus, so they answer that there is none | `NSOpenPanel`, `NSWorkspace`, `UNUserNotificationCenter` (needs a bundle), `effectiveAppearance`. Behind the same `Desktop` | Medium |
| Code that loads again while the app runs | Refused, and says so | The app is opened from a file without a name, which a Mac does not have. A copy with a name of its own | Small |
| An app to give to others | A program for the terminal | A bundle with `Info.plist` and an icon, signed | Small |

Known faults of what is there:

- Closing the session of the Mac is stopped by an open app, as if a person had said no. `should_terminate` has to
  answer later, when the app closed.
- The first frame waits for Metal to compile the shader, in the thread of the window.
- The diagonal cursors for resizing look like the arrow.

## Where the public API only fits Linux

None of these changes is made. `docs/api.txt` is the same on both systems except the first row, as
`zig build api` says on the Mac.

| Where | Why it only fits Linux | The smallest change |
| --- | --- | --- |
| `App.Options.vulkan` | Its `loader` has a type of Vulkan. On a Mac nobody reads any of the three, and an app that asks for `validation` is told nothing | Move it to `App.Options.linux.vulkan`, or say in its comment that other systems ignore it. `complaints` stays 0 |
| `App.Options.app_id`, and `Sources.DesktopOptions.id` | The name of a `.desktop` file. A Mac takes it from the bundle | Say in the comment that a Mac ignores it. The usual form, `dev.gpuzi.basket`, already is a valid name of a bundle |
| `App.Options.linux.layer` | Only Wayland has it. It is already in `linux`, and a Mac answers `LayerShellMissing` | None. It is the model for the others |
| `FontFamily.name` | "As Fontconfig knows it". The names `sans`, `serif`, `mono` and `emoji` are of Fontconfig; here a table turns them into fonts of the Mac | Promise those four names in the comment, for every system |
| `IconFinder` | Looks for themes of freedesktop in `XDG_DATA_DIRS`. A Mac has none, and finds nothing | Move it to `gpuzi.linux`. For a Mac, icons that the app brings |
| `low.Selection.primary` | What is selected, pasted with the middle button, is of X11 and Wayland | Say that only Linux has it. A Mac gives nothing for it |
| `testing.Key`, `testing.MouseButton` | Their numbers are those of the kernel of Linux. The Mac has a table to give the same ones | None needed. Say that they are numbers of gpuzi, which happen to be those of Linux |
| `testing.Symbol` | Its numbers are those of X11 | The same |
| `testing.Geometry.scale_120`, and the one of `HeadlessApp` | Parts of 120 are of `wp_fractional_scale`. The 1 and 2 of a Mac fit exactly | None |
| `HeadlessApp.Raised.word` | The token of `xdg-activation`. A Mac has none | Let it be empty, and say so |
| The usual keys of `TextField` and `TextArea` | `ctrl+left` moves by words, `home` goes to the start of the line. On a Mac they are `option+left` and `command+left`, and `ctrl+left` belongs to the system | A second table, chosen where `primary` is. **The one that a person notices first** |
| `ctrl+y` and `ctrl+insert` in the same table | Nobody expects them on a Mac | They go with that table |
| `ctrl+shift+i` of the inspector | It says `ctrl`, and not `primary` | Decide if it should be `primary+shift+i` |
| `TitleBar`, `WindowState.has_title_bar` | The buttons are at the right, and the app draws them. On a Mac they are at the left, and the system draws them on top | A field in `WindowState` with the room that the system takes |
| `WindowCommand.show_menu` | The menu of the window, of Wayland. A Mac has none | Say that it may do nothing |
| There is nothing for the menu of the app | A Mac app has a bar at the top, with Quit, Copy and Paste. Now it has only Quit | A list of actions in `App.Options`, which Linux ignores. It is the only new idea in this table |
| Scrolling | Only the distance arrives. A trackpad of a Mac also says when the fingers go away, and goes on by itself | Nothing for now: the system already sends the rest of the movement. For the bounce at the end, a phase in the event |
| `ChannelEnd` | It is a socket inside. On a Mac `MSG_DONTWAIT` is not respected when sending, so both ends do not wait and the function does | None: it is behind the function, and it works |
| `Ui.Options.reload` | Needs a file without a name | None in the API: it says that it could not |

## What was learned

Things that no test without a window had shown. The first four are fixed:

1. `addToRunLoop:forMode:` wants the very constant of the common modes. A string with the same letters is another
   mode, which never runs: the window drew one frame and no more.
2. `charactersByApplyingModifiers:` gives the arrow up as `0x1e`, and not as the character that the key event has.
   No arrow worked, though the tests passed with the numbers of the documentation.
3. `activate` does nothing if a terminal is in front.
4. The first image was put in the wrong corner when the window changed its size: the layer counts from below.
5. A click in a window that is not the active one only brings it to the front. It is what a Mac does, and it was
   left like that.

## To see it

```sh
zig build basket                   # The example. It closes with its button, or with command and Q.
zig build counter                  # The one that already existed.
zig build window-check -- /tmp     # Uses the example by itself, some seconds. It takes the focus.
zig build golden -- check tests/golden
```

It needs `freetype` and `harfbuzz`, which `pkg-config` finds, and the command line tools of Xcode.
