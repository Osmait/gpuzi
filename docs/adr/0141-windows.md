# ADR 0141: Windows is being tried

Status: accepted

Closes: nothing.

## Decision

An app compiles for Windows with `-Dtarget=x86_64-windows-gnu` and opens its windows there. It is being tried, as
macOS and X11 are: 1.0 does not promise it (ADR 0081).

1. **Vulkan draws there too.** `vulkan-1.dll` is opened at run time, and only from the folder of the system.
2. **FreeType and HarfBuzz are compiled from their source**, FreeType 2.14.3 and HarfBuzz 15.2.0, because Windows
   has neither. They are lazy packages with their hash in `build.zig.zon`: a build for another system does not
   download them. DirectWrite only says which file has a letter.
3. **What the system does not give in the same way goes in `src/platform/windows`**, chosen by `system.zig`. The
   layers above do not know which system they are on.
4. **Threads wake the loop through a pair of sockets of this computer**, where Unix has `socketpair`.
5. **The first frame of a window is drawn twice.** Wine paints the window white after it and tells nobody.
6. **What the person asked of the system is said as on the others** (#486): less motion, larger texts, and, for an app
   with `hears_power`, that the computer sleeps, wakes up and saves energy.

What is missing, and an app is told so in the same way as on a desktop without it:

- The color emoji of Windows, which are layers of colors. Those that are pictures are read since
  [ADR 0143](0143-an-app-goes-to-any-mac-and-any-linux.md).
- What comes from the bus of a Linux desktop: dialogs of files, notices, the tray, shortcuts in any app, secrets,
  being one process, the screen of others and the screen reader.
- Menus stay inside their window. Nothing is dragged to or from another program, nothing is seen through a
  window, and the input method is the basic one.
- A finger is a mouse with one button, as Windows makes of it, and no pinch is told.
- An app that was open when the person moved the size of the texts for the first time ever hears it the next time that
  it starts: until then there is no place in the registry to listen to.

## Why

- Direct3D would need a second renderer and a second set of shaders. The drivers of the three makers bring Vulkan.
- DirectWrite could also shape and draw the letters. Then a text would measure differently in each system, and the
  tests that compare images would need another set.
- The two libraries are the ones that Linux already uses (ADR 0015), so this adds a way to get them and no new code
  to trust. Asking each person to install them on Windows would leave most without an app.

## Consequences

- Nobody has run it on a real Windows. The tests of `platform`, `gpu` and `runtime` run in wine, and so do the
  windows that were looked at.
- Wine has no sockets with a name in a folder, so three tests of the channels do nothing there.
- `zig build ci` does not compile for Windows: that would download the two packages in every check. With
  `-Dwindows` there are two more steps: `windows-code` compiles the layers and their tests, and `windows-test` runs
  them, on Linux with `-fwine`.
