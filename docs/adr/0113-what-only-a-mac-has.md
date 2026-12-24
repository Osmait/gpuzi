# ADR 0113: what only a Mac has

Status: accepted, 2026-12-24. Evidence: the tests of `src/platform/macos/app_menu.zig` and `mac_only_test.zig`,
"surroundings: a menu of the system is answered by whoever answers the keys", and `examples/guide/mac.zig`.

Closes: nothing.

## Decision

1. **The menus are data**, `AppMenus`, and an item is an action of the app. It is answered by whoever answers
   its shortcut, so a menu has no handlers of its own. AppKit asks before a menu opens whether each one can be
   chosen.
2. **The keys of an item are the first shortcut of its action**, if it is one press with command or control.
   The rest go through the window as always, so that a letter is never taken from whoever writes.
3. **What the system does is a list**, `SystemItem`, and not the name of a method of AppKit.
4. **Links, menus and recent files go through the desktop**, as notices do. What was chosen comes in the queue,
   so a recording has it.
5. **On Linux nothing of it fails.** The menus are kept and nobody shows them, and the commands do nothing.
6. **The panel that shows a file is loaded when it is first asked for**, because its framework is large.
7. **Tabs are off unless the app says so**, as before: an app that does not know of them would get a bar over
   its own title bar.

## Why

GPUI has all of these. An app without its menus does not look like one on a Mac, where people look there for
what an app can do and for its keys.

## Consequences

- The strings of the menus have to stay while the app runs, because their marks are asked for later.
- Closing the first window ends the app, on a Mac too, so there is no notice of opening it again from the Dock.
- Left out: the old full screen without a space of its own, views of AppKit inside of a window, and registering
  a kind of link while the app runs, which its bundle declares.
