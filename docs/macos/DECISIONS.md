# Decisions of the port to macOS

They have no ADR number, because those belong to `main`. Whoever takes this branch gives them one, or not.

## 1. One file for each layer chooses the system

`src/platform/system.zig` and `src/gpu/system.zig` look at the target when compiling, and give the rest of the
layer its `Window`, `Device` and the few calls that differ. `build.zig` asks once more, to link.
No file of Linux has a branch for the Mac inside.

## 2. Everything is written in Zig, without Objective-C

`src/stdx/objc.zig` calls the runtime of Objective-C: `objc_msgSend` with the types of each call, and classes
that are made when the app starts. Nothing in this stage needed a file in Objective-C.
The price: a wrong type or a wrong name is not seen when compiling. Two of the mistakes under "What was learned"
in `REPORT.md` are of that kind, and only a real window showed them.

## 3. AppKit waits, and not `poll`

Events of a Mac do not come from a descriptor. So `MacWindow.wait` asks `NSApplication` for the next event, and
the descriptors of the app (threads, sockets) go in a `kqueue` that is a source of the same loop.

## 4. A turn of the app may run inside of `wait`

While somebody pulls from an edge of a window, AppKit does not return until they let go. `Loop.step` is now two
halves: the wait, and `after_wait`. On a Mac the window calls the second one from inside of the first.
On Linux the same code runs in the same order.

## 5. The display says when to draw

A `CADisplayLink` of the view gives `.frame_taken`, which on Wayland is the answer of the compositor. It sleeps
when nobody draws. It needs macOS 14.

## 6. The shader is compiled when the app starts

The source of `primitive.metal` is inside of the program. So a build needs no Xcode, only its command line tools.
The first start of each app waits for it: 220 ms on an M3 Pro, and 380 when nobody says which version of the language
to take. The next ones take what the system kept, and wait 2.

A thread does it while the system makes the window, which takes some 70 ms and does not need the card. So here the
device starts before the window, and on Linux after it (ADR 0083). What fails arrives from `App.run` in both.

## 7. The same reference pictures as on Linux

`tests/golden` is compared with the pictures that Vulkan made, with the same tolerance. There are no pictures of
the Mac, and `golden update` does not exist there.

## 8. The special keys go by their number

The arrows, enter, delete and the others are known by their key code, which `Events.h` says that no layout
changes. The letters go by what the layout gives. By what they give, delete and backspace could be confused.

## 9. The app comes to the front when it opens

With `activateIgnoringOtherApps:`. The newer `activate` waits until the program in front gives way, and a
terminal does not: the window opened behind it. Apple says that the older one will be deprecated.

## 10. Tests say "primary" where they mean the main key

`primary+c` is ctrl on Linux and command on a Mac, which `Stroke` already knew. On Linux the tests do the same as
before.

## 11. A Mac has its own table of keys, and not an exception in the one of Linux

`elements.zig` chooses between both when compiling. The one of the Mac is made with the page of Apple for its users
and with `StandardKeyBinding.dict`, which AppKit reads. Three things are not as Apple says:

- `home` and `end` go to the edges of the line. In Apple they only scroll, and a field cannot be asked for that.
- `ctrl+left` and `ctrl+right` go to the edges of the line, as in that file, when the system does not take them to
  change the desktop.
- `ctrl+k` deletes up to the end of the line, but there is no `ctrl+y` to bring it back: undo does.

`TextAction` has two values more, `delete_start` and `delete_end`, because `command+backspace` had no action.

## 12. The clipboard is looked for only when it is used

`MacClipboard` takes its pasteboard from outside. The tests give one with a name that nobody else has, and an
assertion stops any test that would touch the one of the person.

## 13. Only the keys of whoever writes go through the input methods

With nobody writing, and with command, a key goes straight to the app. With control it does too, unless something is
being composed. When the system answers with the very letter of the key, the app hears a key like any other, so
shortcuts and games notice nothing. So these do not work while a field has the focus:

- A shortcut with option and a dead key of the layout, as option and E: it is an accent.
- The keys with control that change the mode of an input method before anything is composed.

## 14. A key that is held repeats

The system would show accents to choose from, and then change the letter before the caret. gpuzi does not tell the
system what is written, so it could not. `ApplePressAndHoldEnabled` is off for the program alone, and is not saved.

## 15. In a private text only the sources without words to choose from

The words would show what is private. `allowedInputSourceLocales` leaves only the Roman ones, and is taken away
when the focus goes. An accent that waits is not shown, and only the letter that it makes is written.

## 16. The event that asks to quit is answered when the app closed

It was asked for `should_terminate` to answer later. With `NSTerminateLater` AppKit stays inside of `terminate:`,
and ends the program as soon as it hears yes, so nothing after `App.run` would happen, such as saving. Instead, the
event of the system is suspended with `NSAppleEventManager` and goes on when the window ends. For whoever asked it is
the same: no answer until the app closed. With `hear_close` an app may stay open. It says so with
`Context.keep_window`, and then all that wait hear that it was cancelled (-128). It is not enough that the function of
`hear_close` returned, because the app may be asking the person at that moment. Up to four wait, for an app that never
says it: with a fifth one the first hears that it was cancelled. Nobody hears a yes from an app that is open.

## 17. What floats is a panel without a border, child of its window

It never gets the keys, and a press in it does not bring the app to the front. The system moves it with its window.
It stays inside of `visibleFrame`, which leaves out the Dock and the bar of menus. If the system gives no window, it
is drawn inside of the first one, as before. A press in the title bar closes what floats, because the app hears it as
a press elsewhere.

## 18. The dialogs of files are sheets, and the books are the ones of `Desktop`

`MacDesktop` keeps a `Desktop` without a bus, so the order and the limits of the answers are the same code. Three
things are of a Mac:

- An `NSOpenPanel` has no list to choose one filter from, so all of them count together. Capitals do not matter.
- When saving, the filters do nothing: every file is shown.
- When a dialog ends, the window is asked to take the keys again. AppKit did not give them back by itself.

## 19. Links: a whole text with a scheme, and never a file

As the portals of Linux. `file:` is refused: a link that came from somewhere else could open a program.

## 20. There are no notices without a bundle

`UNUserNotificationCenter` ends a program without one. So the bundle is looked for first, and without it the app
hears that its notice closed, as on a Linux without notices. Decision 24 says what happens with a bundle.

## 21. A drag is always a copy, and the app answers inside of the call

AppKit wants to know at once what would become of what is over the window, so the app has a turn inside of
`draggingEntered:` and `draggingUpdated:`. What arrives goes through the same list of links as on Linux, to have the
same limits. The system may give the accents of the name of a file apart from their letters: it is the same file, and
other bytes.

## 22. The pasteboards of the tests have the number of their process

`pasteboardWithUniqueName` makes its names of the time. Two tests that started together got the same one, and failed
some times. It was so since stage 2, and was seen in stage 3.

## 23. The bundle is made by a tool of ours, and signed by nobody

`tools/mac_app.zig` reads the identifier and the name in the source of the example, from its `App.Options`, so they
are the ones that the app says. They have to be plain texts there. The icon is drawn from its shapes at each size.
`codesign --sign -` uses no account, no certificate and no keychain. The bundle is for the Mac that made it: it looks
for FreeType and HarfBuzz where Homebrew has them.

## 24. The person is asked about notices with the first one, and the system is asked with each one

The system remembers the answer and shows its question only once, so asking again is free, and an app hears it if they
change their mind in the settings. Notices that come before the answer wait for it. Four things to know:

- After a press the notice is gone, so the app hears the press and then that it closed, as on Linux.
- Pressing the notice brings its window to the front. Pressing one of its buttons does not.
- `.critical` is shown as `.normal`: more than that needs a permission that Apple gives. `.low` does not light up the
  screen. There are no sounds.
- One that stayed from another run of the app is of nobody.

## 25. The code that loads again is copied with a name

The loader of a Mac gives back the library that it has when the file is the same one, and there are no files without
a name. Each copy goes to a folder made by `mkdtemp`, which only the person can read, and which goes when the app
ends. If the app is killed, the folder stays until the system cleans its temporary files. A library that is cut is
refused by the loader itself, so nothing here looks inside of it.

`kqueue` does not say when whoever writes has finished, as `inotify` does. The file has to rest 40 ms first.

## 26. The three buttons stay, and the app is told how much room they take

`WindowState.system_buttons` is a new field, zero by default and always zero on Linux. The place is always the corner
at the top left, so it is only a size. `TitleBar` leaves it free and draws no buttons, also in a dialog. In full
screen it is zero, because the system hides them. In a recording it takes a bit that was always zero, so the format
has the same version and the old recordings are read as before.

The system moves the window, from the event of the press. A double press does what the person chose in the settings:
to zoom, to minimize, or nothing. To fill the screen is newer and has no public name, so it zooms. Only the app knows
where its title bar is, so it says when it was pressed twice, and `.maximize` never means anything else.

A window with only one size said that it was maximized, because `isZoomed` says so. Not any more.

## 27. A shortcut of any app is taken for this app alone

`RegisterEventHotKey` is the only way that asks the person for no permission. By default it says yes also when another
app has the same keys, and then who hears them is a matter of luck. Measured on macOS 27.2.1, with keys that nobody
uses: asked for alone (`kEventHotKeyExclusive`), it fails when another app has them alone too, and a `.ready` is true.
It does not fail when the other app shares them, and nothing of the system says that somebody does.

It also says yes to the keys of the system itself, such as those of Spotlight, and the app never hears them. So the list
of those is read first, with `CopySymbolicHotKeys`.

It takes a place on the keyboard and not a letter. The place is looked for by asking the layout what each key writes, as
a window does with a key that is pressed, and again when the person changes the layout.

## 28. A window that is put away is ordered out, and stays

It is not minimized, because it would stay in the Dock, and it is not closed, because its surface and its link with the
screen would have to be made again. One in full screen leaves it first: otherwise its space stays, black. Opening the
app again in the Dock or in the Finder brings back the first window, when no other one is on the screen.

Bringing it back uses `activateIgnoringOtherApps:`. The newer `activate` waits for the app in front to give way, which
only happens when that app knows of it, and here the person pressed keys in an app that knows nothing.
