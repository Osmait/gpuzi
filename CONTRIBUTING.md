# Contributing to gpuzi

Thank you for looking at this. An error that you describe well helps as much as code.

## An error

Open an issue with the form for errors. The best one has a small app or the steps that show it, what you
expected, what you saw, and your system. A crash of gpuzi is always an error of gpuzi, also when your app gave
it something absurd.

If it lets somebody do harm, do not open an issue: [SECURITY.md](SECURITY.md) says what to do.

## An idea

Open an issue before writing code for something large: a new control, a new system, a change of the API. It may
not fit, and it is better to know before the work. Say what you want to make with it.

These are not going to be accepted for now:

- A new dependency, unless there is no other way. It needs a decision record first.
- Code copied from another project without its license and its notice.
- A markup language, or a backend for the web.

## A change

```sh
git clone https://github.com/Osmait/gpuzi && cd gpuzi
zig build check      # after each change: format, style, unit tests, and a short simulation
zig build ci         # everything, before you send it
```

[docs/guide/start.md](docs/guide/start.md) says what to install. `zig build ci` also needs the Khronos
validation layer and a Vulkan driver in software, such as lavapipe. In Ubuntu 24.04:

```sh
sudo apt-get install vulkan-validationlayers mesa-vulkan-drivers xkb-data libx11-data
```

`zig build ci` takes forty minutes or more with twelve processors, and some 20 GB of disk in `.zig-cache`. If your
computer cannot, send the change with `check` passing and say so: GitHub runs everything.

Zig writes `failed command` after a test that left a warning on the screen, also when it passed. What counts is
the number that the build ends with: `echo $?` says 0 when everything passed.

1. **Start with a check that fails.** For an error, the shortest thing that shows it.
2. **Make it pass,** and look for the same mistake elsewhere.
3. **An error gets its entry in `tests/bugs.zon`,** with the check that notices it and the one
   that looks for others like it.
4. **A change that breaks an app** goes to [docs/migrating.md](docs/migrating.md) too.
5. **Send one thing in each pull request,** with a message that says why and not only what.

[AGENTS.md](AGENTS.md) has these steps in detail, [docs/STYLE.md](docs/STYLE.md) how the code is written, and
[docs/ARCHITECTURE.md](docs/ARCHITECTURE.md) which part may use which. The build checks most of it, so nobody
has to argue about it in a review.

Code written with the help of an AI is welcome under the same rules: whoever sends it has read it, understands
it and answers for it.

## What you agree to

What you send is under the [Apache 2.0](LICENSE) license, as its section 5 says. There is nothing to sign.
Please treat others well: [CODE_OF_CONDUCT.md](CODE_OF_CONDUCT.md).
