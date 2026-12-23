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
