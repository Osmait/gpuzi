# ADR 0111: passwords that the desktop keeps

Status: accepted, 2026-12-24. Evidence: `portals.dialogs`, where an invented service keeps, finds and
forgets a password, and a stranger says that the person agreed; the tests of `src/stdx/desktop.zig` and
`src/platform/macos/desktop_test.zig`.
Closes: nothing.

## Decision

1. **`Context.find_secret`, `keep_secret` and `forget_secret`** ask whoever keeps the passwords of the
   person: the Secret Service on Linux, and the keychain on a Mac. No library is needed for either.
2. **A place has one account and one secret.** Keeping another account takes the place of the one before.
3. **One question at a time in the whole app**, and each one has one answer: `done`, `nothing`, `refused` or
   `failed`. One that is asked while another one waits hears `failed`.
4. **The secret lives as long as the function that hears it.** The copies of gpuzi are written over after it.
5. **A recording has how long a secret was, and not what it said.**

## Why

- The names of what is searched, `url` and `username`, are the ones of GPUI, so an app that changes from one to
  the other finds what it kept.
- **The new item is made before the old one goes.** The other way around, a failure in the middle would leave
  the person without a password.
- **On a Mac each question has a thread.** The keychain does not return until the person answers, and AppKit
  would stop meanwhile.
- Only who answers the calls may say that the person agreed. Any program can send that signal.

## Consequences

- The secret goes over the bus of the session as it is, which is what `plain` means there. Whoever can read
  that bus can also ask for the password. GPUI hides it on the way, and the end is the same.
- What the bus read stays in its own memory until other messages take its place. Only the copies that the app
  gets are wiped.
- A secret has at most 4 KiB, and the place 512 bytes. With more the answer is `failed`.
- A replay sees a secret of asterisks, so an app that connects with it does not do the same there.
