# Giving an app to somebody

`add_bundle` makes of a program what a person installs. It is a function of the `build.zig` of gpuzi, so the
`build.zig` of an app imports it by the name that gpuzi has in its `build.zig.zon`:

<!-- from tests/external_consumer/build.zig -->
```zig
const gpuzi_build = @import("gpuzi");
```

Here `gpuzi` is the dependency, and `consumer` the program that `b.addExecutable` gave:

<!-- from tests/external_consumer/build.zig -->
```zig
    const step = b.step("bundle", "Make what a person installs");
    gpuzi_build.add_bundle(b, gpuzi, step, .{
        .program = consumer,
        .id = "org.example.counter",
        .name = "Counter",
        .version = "1.2.0",
        .icon = b.path("src/icon.png"),
        .links = &.{"counter"},
        .files = &.{.{ .name = "Count", .extension = "count", .mime = "text/plain" }},
        .deb = .{ .maintainer = "Somebody <somebody@example.org>" },
        .app_image = .{ .runtime = runtime },
        .mac_signature = mac_signature,
    });
```

`zig build bundle` leaves in `zig-out`:

| For | What | How it is installed |
| --- | --- | --- |
| Linux | `counter-1.2.0` and `counter-1.2.0.tar.gz` | What is inside of the folder goes to `~/.local`, or to `/usr` |
| Debian and Ubuntu, with `deb` | `counter_1.2.0_amd64.deb` | `sudo apt install ./counter_1.2.0_amd64.deb` |
| Any Linux, with `app_image` | `counter-1.2.0-x86_64.AppImage` | It opens as it is |
| macOS | `counter.app` | It is dragged to Applications |
| macOS, with `mac_signature` | `counter-1.2.0.zip` | It is opened, and what is inside dragged to Applications |

- `id` has to be the `app_id` of the window. By it a desktop knows which window is of which app, and shows its
  icon.
- `icon` is a square PNG of 128, 256 or 512 pixels on each side. The largest looks best on a Mac.
- `version` goes in the names of the files, and in what a Mac says of the app.
- The last three are optional, and each one has its part below.
- A name with a line break, or an identifier with a space, stops the build and says why.

Compile it with `-Doptimize=safe`. A debug build is many times larger and slower.

## For Linux

- `deb` needs who keeps the package, as `NAME <MAIL>`. Everybody who gets it can read that. `depends` adds other
  packages, for an app that opens more libraries than gpuzi.
- `app_image` needs the runtime: the small program that such a file starts with, which is of the project AppImage.
  Download `runtime-x86_64` or `runtime-aarch64` from
  [its page](https://github.com/AppImage/type2-runtime/releases), for the processor of the program, keep it
  beside your code and give it with `.runtime = b.path("runtime-x86_64")`. The build does not download it.
- A program needs a C library at least as new as the one that it was compiled for, which by default is the one of
  your computer. The `.deb` says so, and an older system does not install it. For older systems, compile it in
  one of them.

## For every Mac

Without `mac_signature` an app is signed only for the Mac that made it. For others you need an account of a
developer of Apple, and in the keychain a certificate of the kind Developer ID Application. Xcode makes one in
Settings, Accounts, Manage Certificates.

Once, keep in the keychain what Apple asks for. The command asks for the password, which is one
[only for apps](https://support.apple.com/102654) and not the one of the account:

```sh
xcrun notarytool store-credentials my-notary --apple-id YOUR_MAIL --team-id YOUR_TEAM
```

gpuzi uses FreeType and HarfBuzz, which on your Mac are the ones of Homebrew. Another Mac may not have them, and
a signed app cannot load what somebody else signed. With `own_libraries` they are compiled into the app:

<!-- from tests/external_consumer/build.zig -->
```zig
    const dependency = b.dependency("gpuzi", .{
        .target = target,
        // Other Macs have neither FreeType nor HarfBuzz.
        .own_libraries = notary != null,
    });
```

The build downloads their source the first time. It stops and says so if the app still needs a library that is not
of the system, also one of your own.

Say too for which Macs it is. Without `-Dtarget` it is only for a macOS as new as yours:

```sh
zig build bundle -Doptimize=safe -Dtarget=aarch64-macos.14.0
```

macOS 14 is the oldest one for gpuzi. A Mac with an Intel processor needs another app, with
`-Dtarget=x86_64-macos.14.0`.

Then the bundle asks for `.mac_signature = .{ .notary_profile = "my-notary" }`. The build signs the app, sends a
copy to Apple, waits for its answer, which may take some minutes, and puts it in the app. If Apple says no, the
build stops, and `xcrun notarytool log` says why.

- Without `notary_profile` it is only signed. That is quick and good for trying, but another Mac still warns.
- With more than one certificate of that kind, `identity` says which one, with its whole name.
- `entitlements` is a file with what the app asks to be allowed, as `codesign` takes it.
- The build sees neither the certificate nor the password: only their names.

## Links and files

With `links`, the system opens the app for `counter:anything`. With `files`, it is one of those that can open
a file of that kind. How they come to the app is in [outside.md](outside.md): on a Mac with `Ui.hear_links`,
and on Linux in the arguments of the program,
which `Ui.give_to_first` gives to the process that is open already.

On Linux, after copying the folder by hand, this tells the desktop about them:

```sh
update-desktop-database ~/.local/share/applications
```

## What it does not do yet

- A program for a Mac is packed on a Mac, whose system signs it, and for one kind of processor each time.
- On Linux the libraries of the system are not in any of the packages. The other computer needs the ones of
  [start.md](start.md), and a system at least as new as the one where the app was compiled.
- It makes no `.rpm` and no Flatpak, and an app does not update itself.
