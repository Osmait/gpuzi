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
What it costs at the start was not measured.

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
the same: no answer until the app closed.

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

## 20. There are no notices

`UNUserNotificationCenter` needs a bundle and a permission of the person. Neither was there to try it, and code that
nobody saw working would be a promise. The app hears that its notice closed, as on a Linux without notices. That is
so with a bundle too.

## 21. A drag is always a copy, and the app answers inside of the call

AppKit wants to know at once what would become of what is over the window, so the app has a turn inside of
`draggingEntered:` and `draggingUpdated:`. What arrives goes through the same list of links as on Linux, to have the
same limits. The system may give the accents of the name of a file apart from their letters: it is the same file, and
other bytes.

## 22. The pasteboards of the tests have the number of their process

`pasteboardWithUniqueName` makes its names of the time. Two tests that started together got the same one, and failed
some times. It was so since stage 2, and was seen in stage 3.
