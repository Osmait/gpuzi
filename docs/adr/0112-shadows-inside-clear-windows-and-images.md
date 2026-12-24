# ADR 0112: shadows inside, clear windows and apps without a window

Status: accepted, 2026-12-24. Evidence: `golden.inner_shadows`, `golden.image_app`, the frame system of the
simulator, and `examples/guide/glass.zig` seen over another window in Hyprland.

Closes: nothing.

## Decision

1. **`Paint.shadows` holds up to three more shadows**, each one outside or inside of the box, with its own
   spread. `Element.shadow` stays as it is, for the one that most elements have.
2. **One inside is a shape of its own, `inner_shadow`**, and not a picture. The shader measures how far a pixel
   is from the box moved and made smaller, so it costs what a rectangle costs, whatever its blur.
3. **It is within the border**, over the fill and under what the element holds, as in CSS. The light does not
   turn with the box.
4. **`App.Options.backdrop` says what is seen through a window**: nothing, the desktop, or the desktop blurred.
   With the first one the alpha of `background` still counts for nothing, so no app looks different.
5. **The blur is the one of the desktop**: `ext-background-effect-v1` on Wayland and `NSVisualEffectView` on a
   Mac. Where there is none, the window is only clear.
6. **`ImageApp` paints a view into an image**, with the same GPU code and without a desktop. It draws until the
   view rests, so that pictures and movements are finished.

## Why

GPUI has all of them except the last one on Linux, where its `render_to_image` is not there. Panels that look
pressed, two shadows for one card and a bar that lets the wallpaper through are common on both desktops.

A blur of our own would need what is behind the window, which Wayland gives to nobody.

## Consequences

- `Paint` has 13 fields and a primitive has a new kind, which moved the numbers of the others in the shaders.
- An app that wants a clear window has to give `background` some transparency, and paint nothing solid over it.
- A blurred window cannot stop being one while it is open.
- The old protocol of KDE for the blur is not used, so an old Plasma shows such a window only clear.
