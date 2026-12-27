# What comes from others

gpuzi is under the [Apache 2.0](LICENSE) license. This is what is not of gpuzi, with the license of each thing.

## In an app made with gpuzi

An app that is given to others carries these, or uses them from the system. Their licenses ask to keep their
notices.

| What | License | How it gets there |
| --- | --- | --- |
| [vulkan-zig](https://github.com/Snektron/vulkan-zig), by Robin Voetter | MIT | A package of the build |
| [zig-wayland](https://codeberg.org/ifreund/zig-wayland), by Isaac Freund | MIT | A package of the build, on Linux |
| [Vulkan-Headers](https://github.com/KhronosGroup/Vulkan-Headers), by The Khronos Group | Apache 2.0 or MIT | The description of Vulkan that the build reads |
| [FreeType](https://freetype.org) | FreeType License or GPL 2 | From the system. On Windows, and on a Mac with `own_libraries`, it is inside the app |
| [HarfBuzz](https://harfbuzz.github.io) | Old MIT | The same |
| Vulkan loader, Wayland, xkbcommon, Fontconfig | Apache 2.0 and MIT-like | From the system |
| PipeWire, libxcb and its companions | MIT | From the system, only when an app needs them |
| Protocols of [wlr](https://gitlab.freedesktop.org/wlroots/wlr-protocols) and [wayland-protocols](https://gitlab.freedesktop.org/wayland/wayland-protocols) | [MIT and MIT-like](src/platform/protocols/LICENSES.txt) | Four files in [src/platform/protocols](src/platform/protocols/README.md) |
| Tables of [Unicode](https://www.unicode.org) 18 | [Unicode License v3](src/text/UNICODE-LICENSE.txt) | `src/text/unicode_tables.zig` is made from its files |

An app with FreeType inside has to say so in its documentation, as the FreeType License asks: *"Portions of this
software are copyright © The FreeType Project (https://freetype.org). All rights reserved."*

The default colors of `Theme` are those of [Catppuccin](https://github.com/catppuccin/catppuccin) Mocha, which
is under the MIT license.

## Only in the tests

No app carries these.

| What | License | Where |
| --- | --- | --- |
| Pieces of three [Noto](https://github.com/notofonts) fonts | [SIL Open Font License 1.1](tests/fonts/OFL.txt) | [tests/fonts](tests/fonts/README.md) |
| Cases of layout of [Taffy](https://github.com/DioxusLabs/taffy) | [MIT](tests/taffy/LICENSE) | `tests/taffy` |
| [PngSuite](http://www.schaik.com/pngsuite/), by Willem van Schaik | [Its own, which allows any use](tests/png_suite/PngSuite.LICENSE) | `tests/png_suite` |
| Test files of Unicode 18 | [Unicode License v3](src/text/UNICODE-LICENSE.txt) | `tests/unicode/data` |

## Ideas

The way of working comes from [GPUI](https://www.gpui.rs/), and the rules of the code from
[TigerStyle](https://github.com/tigerbeetle/tigerbeetle/blob/main/docs/TIGER_STYLE.md). They were read and not
copied.
