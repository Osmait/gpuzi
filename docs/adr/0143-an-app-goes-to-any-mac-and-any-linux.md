# ADR 0143: an app goes to any Mac and any Linux

Status: accepted, 2026-12-25.

Closes: nothing.

It adds what [ADR 0135](0135-packing-an-app.md) left out, except for an app that updates itself.

## Decision

`add_bundle` makes three more things, each one only for whoever asks for it.

- `deb`: a package of Debian and Ubuntu. It says who keeps it, which the app has to give, and what it needs: the
  libraries of gpuzi, the C library that the program was compiled for, and what the app adds.
- `app_image`: one file that opens in any Linux without being installed. It starts with the runtime of the
  project AppImage, which the app gives as a file. The disk that goes after it is written by `tools/squashfs.zig`.
- `mac_signature`: a bundle signed with a certificate of a developer of Apple, with the hardened runtime and the
  time of Apple. With a profile, the app is also sent to Apple, and its answer is put in the bundle. A `.zip` is
  made of the result, which is what goes to others.

For a Mac, the option `own_libraries` of gpuzi compiles FreeType and HarfBuzz into the app, from the same source as
for Windows ([ADR 0141](0141-windows.md)). An app that is signed for others and still needs a library that is not of
the system is refused. Linux keeps using those of its system, because Fontconfig brings FreeType with it.

That FreeType has no reader of PNG, and the emoji of a Mac are PNG files inside of a font. When FreeType cannot give
the picture of a glyph, HarfBuzz says where it is, and the reader of PNG of `scene` reads it. Some are only another
one turned around, which HarfBuzz does not say, so `text` looks for that itself. It gets the reader from `runtime`,
as it knows no layer but `stdx`. With the font of Apple, 866 glyphs were the same as the ones of FreeType.

The build knows the certificate and the profile only by their names in the keychain. It never sees a key or a
password, so it cannot write them anywhere.

## Why

- Who downloads an app for a Mac that nobody signed is told that it may be harmful, and most people stop there.
- A folder in a `.tar.gz` is enough for who knows Linux, but not for who only opens a file (#222).
- `dpkg-deb`, `mksquashfs` and `appimagetool` are not in every system. The three formats are small when only what
  an app needs is written, and so an app is packed for Linux with only Zig.
- The runtime is a program of others, for a processor. This repository does not bring it, and the build does not
  download it: who makes the app chooses the version, and sees that it is there.
- The disk is compressed with the only method of the standard library that the runtime can read too.

- The first app that was signed did not start: it needed the libraries of Homebrew, and a signed app cannot load what
  somebody else signed. Taking those libraries along would also work, but they only run in a macOS as new as the
  one of who builds, and they bring five more with them.
- Compiling libpng too would be one more library to trust, for what this repository already reads.

## What is left out

- `.rpm` and Flatpak.
- The libraries of the system. The AppImage uses those of the computer where it opens, as the driver of the
  graphics card has to be of that computer, so it needs the ones of `docs/guide/start.md`.
- A signature of the packages for Linux.
- One app for both kinds of processor of a Mac.
- Updating the app by itself.

## Checks

The tests of `bundle` read the packages back with another reader, and say what is refused: a runtime for another
processor, one that would not find its disk, a version or a line that Debian would not take, and a profile
without a certificate. The check `external_consumer` runs the program that is in the `.deb`. The words that
`codesign` gets are tested, and the signature itself only by hand, as it needs the certificate of a person. A test
compares the emoji of FreeType with those that are read without it.
