# ADR 0053: what the desktop does for an app

Status: accepted, 2026-12-21. Evidence: `portals.dialogs`, `portals.notifications` and the system `queue` of
the simulator.
Closes: nothing.

## Decision

1. **An app says in `Sources.Options.desktop` that it wants something of the desktop.** Without it nothing is
   connected and nothing is reserved.
2. **It asks through its context**: `color_scheme`, `choose_files`, `open_link`, `show_notice` and
   `close_notice`. The answer runs one of its functions later, as a paste does.
3. **What the desktop says arrives through the event queue**, one piece of news at a time and in one order with
   the rest. The next one waits in the platform until the app heard the one before, so nothing is lost and the
   queue needs one place.
4. **Every question has one answer.** Without a portal, with one that refuses, or with a bus that goes away, a
   dialog answers `failed` and a notice answers `closed`.
5. **Files and links go through the portals. Notices go to `org.freedesktop.Notifications`.**
6. **A window has one dialog at a time**, and a dialog is over its window: the compositor gives the window a
   name for other programs (`xdg-foreign`), and the portal gets it.
7. **Pressing a notice brings its window to the front**, with the word that the desktop gives for it
   (`xdg-activation`). Its buttons do not: they may be for not looking at the app.

## Why

- The portals are how a dialog is the one of the desktop, also inside a sandbox, and they need no library.
- The portal of notices wants to know which app speaks, and outside a sandbox it guesses it from how the app
  was started. The older interface asks for nothing and every desktop has it.
- Text of the app may be anything, such as the name of a file that is no text. The bus closes the connection
  of who sends that, so the wrong bytes are changed for a sign and the rest is said.

## Consequences

- A dialog tells at most 256 paths and 16 KiB of them. With more it answers `failed`, because half of what
  was chosen is worse than nothing.
- Of 16 notices at the same time all is heard. With one more, the first one stays on the screen and is not
  heard any more.
- The body of a notice is always written without marks. A desktop that does not read marks may show `&lt;`
  where the app wrote `<`.
- Recordings keep what was chosen, with the names of the files. They have another version.
- Only the first press is a word that raises a window, and only in a desktop that has `xdg-activation`.
