# Changelog

What each version brought, the newest first. What an app has to change is in
[docs/migrating.md](docs/migrating.md), and the reasons are in the [decision records](docs/adr).

Until 1.0, a new middle number may break an app and a new last number never does.

## Not in a version yet

**Fixed**

- With several windows, a view that asked who has the focus, how large something is, how far it is scrolled or
  which rows are seen was sometimes answered about another window.
- An empty list of options, a number that is none, and bytes that are not text in a control no longer end the
  app.
- A `Dialog` in a window lower than it scrolls, so its buttons are always within reach.
- `ImageApp` lets time go on, so what moves is painted at its end, and its PNG says which colors it has.
- A timer that also asks something of a window no longer freezes the app.
- A window with more shapes in its drawings than are remembered only works out again those that do not fit.
- On Linux an app that is opened again comes to the front also from a terminal, and in GNOME.
- X11: menus stay inside of the screen, the mouse goes on after something is dragged, and long texts are pasted
  whole.
- Windows: a minimized window rests, what moves goes as fast as the screen, F10 does not take the keyboard, and
  bold text is bold.
- What a portal, a keyring or an icon theme says wrong no longer ends or freezes the app.

**Changed**

- `zig build check` is what to run after each change of gpuzi, and whole apps are used at random
  ([ADR 0144](docs/adr/0144-the-checks-guard-the-code-and-not-the-plan.md)).

## 0.8.0, 2026-12-25

**New**

- Windows of any kind: without a frame, always in front, of a fixed size, or that let the pointer through.
- X11, when there is no Wayland. It is being tried.
- Windows, which is being tried and has only run in wine.
- Videos, views of the system on a Mac, and the picture of another screen or window.
- An app without a window: the tray and shortcuts that are heard in any program.
- Dialogs that have to be answered first, what closes while it leaves, springs and patterns.
- BMP, TIFF, ICO, CUR and the PBM family, and the colors of Display P3.
- Shortcuts that a person writes in a file.
- Packages: `.tar.gz`, `.deb`, AppImage, and an app for any Mac.
- `context.paint_window` makes a picture of an open window.

**Fixed**

- 107 issues. The ones that an app may notice are in [docs/migrating.md](docs/migrating.md).

## 0.7.0, 2026-12-24

- The errors of `App.init` and `App.run` have names of gpuzi, the same on every system.
- What is asked to have the focus is scrolled into view, and a tooltip lets the pointer through.
- What the shaping of a text answered is kept for when it comes back.
- 27 errors fixed.

## 0.6.0, 2026-12-24

- VoiceOver, services and the menus of a Mac.
- Fields for passwords, shadows inside, windows that let what is behind be seen, and letters with stripes.
- More of the lines of CSS, more styles for lines, keys pressed in order, and gestures with fingers.
- News of the computer: that it sleeps, its power and its network.

## 0.5.0, 2026-12-24

- A view knows its window and its place, and any element can be brought into view.
- A window can ask before it closes, and can keep the screen awake.
- Menus, tooltips and selects go on being drawn after their first four images. An app with 0.4.0 should move.

## 0.4.0, 2026-12-24

- Windows and channels have a type of their own, so that one is never taken for the other.
- The memory of a window is what it uses, and what did not change is taken from the frame before.
- Large images have smaller copies, and edges fall on whole pixels.
- macOS is in the same code. It is being tried.

## 0.3.0, 2026-12-23

- The graphics card opens while the first view is drawn, so an app starts sooner.

## 0.2.0, 2026-12-22

- What only one system has is in a place of its own, such as `gpuzi.linux`.
- A list opens where it was left, and texts that are only read can be selected.

## 0.1.0, 2026-12-22

The first version whose interface is written down and compared in every change: layout, text, controls, lists,
images, animation, several windows, the desktop, screen readers, and the tools.
