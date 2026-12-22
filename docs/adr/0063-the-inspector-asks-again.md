# ADR 0063: the inspector asks for everything again, and keeps nothing

Status: accepted, 2026-12-22. Evidence: the checks of `tests/inspector` and `golden.inspector`.
Closes: nothing.

## Decision

1. **Ctrl+Shift+I turns it on and off** in any window of an app. What is under the pointer is marked, and a
   panel says the file and the line that made it, its size and place, everything that its view said of it, and
   what it is inside of, each with its line. A click holds it, and the arrows go around, inside and beside.
2. **It works as a screen reader does (ADR 0051):** when somebody looks, every view is described again in memory
   that is free between frames. Only then the builder writes down who called it. Nothing is kept in the tree.
3. **The place in the code is the address of the call,** and Zig finds its line in the debug information of the
   program, as for a stack trace. So an app says nothing for it: no macro, no name, no argument.
4. **The functions of the builder that open something are `noinline`.** In a fast build they would be a part of
   who calls them, and the address would be of somebody else.
5. **The panel is a view in a frame of its own,** painted over the one of the app. The tree of the app, its
   focus and its scene are the same with it and without it.
6. **Enter copies the place, and `on_open` gets the file and the line,** for who wants their editor to go there.
   gpuzi starts no programs.
7. **It is there in a debug build, and in another one if the app asks for it.** Otherwise nothing is reserved.

## Why not something else

- A place that the app passes with `@src()`: it would be one more thing to write in each element, and what
  nobody writes is what is looked for.
- Keeping the address in each node: 8 bytes for each one in every app, for a tool that is off.
- Another window for the panel: the desktop would put it anywhere, and an app reserves its windows at the start.

## Consequences

- While it is on, the app gets only the wheel. The menus that float are painted inside of the window.
- An element that a control of gpuzi made says the line of gpuzi. What it is inside of says the line of the app.
- A view that says something else each time that it is asked has no line, because it cannot be paired.
- In a fast build the compiler may join two calls that are the same in two branches, and both say one of the
  lines. A debug build and a safe one were right for every element of the chat.
- A program without debug information says so. The first line takes a moment, because Zig reads the program.
- The library of Zig must not get the allocator of the app for this: in a debug build that one looks at the
  stack for each piece of memory, and waits for ever for the lock that the search holds.
