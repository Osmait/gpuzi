# Making an app with gpuzi

This guide is for somebody who knows Zig and has never used gpuzi. Read the first two pages in order. The
others can be read when you need them.

| Page | What it is about |
| --- | --- |
| [start.md](start.md) | What to install, a new project, and a first window |
| [model.md](model.md) | Entities, views, handlers, and when a view is described again |
| [layout.md](layout.md) | Boxes, rows, columns and grids; colors; texts and their styles |
| [lists.md](lists.md) | Long lists, with rows of one height or of any height |
| [controls.md](controls.md) | Text fields and other controls; shortcuts and the focus; menus and popups |
| [images.md](images.md) | PNG and SVG images, photos, and videos |
| [motion.md](motion.md) | Springs and transitions, images that turn, and stripes that move |
| [outside.md](outside.md) | Timers, threads, dialogs of files, notices, the tray, shortcuts of any app and the clipboard |
| [tools.md](tools.md) | Tests without a screen, the inspector, and code that loads again in an open window |
| [packing.md](packing.md) | What a person installs: a folder and a `.tar.gz` for Linux, and a bundle for a Mac |
| [limits.md](limits.md) | What limits are, and the errors that you will meet first |

## What to expect

- gpuzi is for Linux, with Wayland and a driver of Vulkan 1.3.
- Three more are being tried. For macOS 14 or newer, [the report](../macos/REPORT.md) says what works and what does not.
  For X11, [its ADR](../adr/0134-x11.md) does: an app opens there by itself when there is no Wayland.
  For Windows, [its ADR](../adr/0141-windows.md) does. It was only run in wine.
- The version is 0.9.0. The API may still change, and [migrating.md](../migrating.md) says how to follow it.
- It needs Zig 0.17.1 and no other version.

## The code in these pages

Every piece of Zig here comes from a program in [examples/guide](../../examples/guide). The line above each
piece names its file in the source of the page. `zig build check-guide` fails when a page and its file differ.
It also uses every one of those programs without a screen.

From a copy of the repository, `zig build guide-form` opens the program of `examples/guide/form.zig`, and the
same goes for the others.
