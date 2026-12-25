# ADR 0135: the build of gpuzi packs an app

Status: accepted, 2026-12-25.

Closes: nothing.

[ADR 0143](0143-an-app-goes-to-any-mac-and-any-linux.md) adds the signature, `.deb` and AppImage later.

## Decision

`build.zig` has a public function, `add_bundle`, that an app calls from its own `build.zig`. gpuzi is already
a dependency there, so nothing else is installed. It runs `tools/bundle.zig`, which is now one of the
published files. `mac_app` uses the same code for the examples.

- For Linux it writes a folder with `bin` and `share`, and a `.tar.gz` of it. Unpacked in `~/.local` or `/usr`
  it is installed, and any packer of a distribution starts from the same folder.
- For macOS it writes a bundle with its links and its kinds of files, signed for the same Mac.
- The name, the identifier, the links and the kinds of files go into files that the system reads. What could
  break one of those files, or leave its folder, is refused.
- The archive has no times and no names of people, so the same app gives the same bytes.
- The icon is one PNG, used as it is. Reducing it to other sizes would need code that the build does not have,
  and both systems do it.

## Why

Whoever finished an app had to learn alone how a bundle of a Mac is made, and what a desktop of Linux reads.
Some features also depend on it: a Mac only gives links to an app whose `Info.plist` says them. There was a
tool for the bundles, but only for the examples of this repository (#222).

## What is left out

- A signature for other people, and its notarization. They need an account and a certificate that nobody has
  given to this project, so they could not be tried. When they are made, the certificate stays in the
  keychain, and the build never sees a password.
- `.deb` and AppImage. The folder is what they would start from.
- Updating the app by itself.

## Checks

The tests of `bundle` say what each system reads, what is refused, and that the archive is the same twice. The
check `external_consumer` packs a project from outside with only the published files, unpacks the archive and
runs the program that is in it.
