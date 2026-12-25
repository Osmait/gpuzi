# ADR 0128: the screen and the backdrop of a window change while it is open

Status: accepted, 2026-12-24. Evidence: `W6` in the plan.

Closes: nothing.

It takes the last group of the list of [ADR 0122](0122-what-is-left-of-gpui.md) into phase 12.

## Decision

1. `WindowCommand.backdrop` changes whether what is behind is seen, and `WindowAsked.backdrop` says it for each
   window. Before, it was of the app and only at the start.
2. `WindowCommand.display` and `WindowAsked.display` say the screen, with the numbers of `Context.display`.
   `App.Options.display` is for the first window.
3. On a Mac the window goes to the middle of that screen. On Wayland a program cannot place its windows, so
   the number is kept for when the window takes the whole screen, which is the only case where the desktop asks.
4. A window that lets the desktop through needs images of another kind from Vulkan. The schedule of the frames
   replaces them as it does with another size, giving the old ones, and a frame that started still ends on them.

## Why

- **Vulkan has to receive the old images.** Taking them as lost would be simpler, but a window cannot have two
  sets of images in use, and some drivers refuse the second one.
- **Letters with stripes are only right over a color that is known.** The window goes to gray letters while it
  is clear and back again later. The pipeline of the stripes draws both, so none is created.

## Consequences

- The background of the app needs some transparency, or nothing is seen through it. With `.solid` its alpha
  does not count, so an app can say one from the start and change only the backdrop.
- On Wayland the screen of a window that is not full is still the one that the person or the desktop chooses.
