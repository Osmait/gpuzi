# ADR 0038: popups are floats shown elsewhere

Status: accepted, 2026-12-20. Evidence: the checks of U3, when they pass.
Closes: nothing.

## Decision

1. **A popup is an element that floats.** `Element.floats` puts the view that it shows aside while the
   rest of the window is composed, and composes it after everything else, cut by nothing: in the
   window, the window is its edge anyway, and in a popup that leaves the window it must not be cut
   where the window ends. It gets the clicks first, and a press outside of every view that floats tells the element that floats
   it through `on_click`, and does nothing else. The tree, the frame, the tests and the simulator know
   only this, so they stay the same with and without a compositor.
2. **On Wayland each float is shown in an `xdg_popup`.** Its box in the window is the anchor of an
   `xdg_positioner`, which may slide it so that it stays on the screen, also beyond the edges of the
   window. A popup takes no grab: the keyboard stays with the window, so the keys of a select or a
   menu work as they do without a compositor. A press elsewhere in the window closes it, as in 1, and
   so does the window losing the focus, which is what a press in another app does.
3. **The window draws what comes before the first float, and each popup draws its own range.** The
   primitives of the floats are already the last ones of the scene, one range for each. A popup draws
   its range with its box moved to its corner: the shader gets that origin as a push constant, as it
   gets the size of the window. The popups share the device, the pipeline and the glyph atlas of the
   window. The images of a popup that closes are kept for the next one, as the budget of phase 6 says.
4. **The input of a popup is turned back into the coordinates of the window**, from the box that the
   frame gave it, not from where the compositor put it. So the hit areas of the frame are right wherever
   the popup went, and nothing else has to know about it.
5. **Without a compositor the floats stay in the window.** That is the headless window, the replay and
   the simulator, and a compositor that closes a popup by itself (`popup_done`): then all the floats are
   drawn in the window, as they were composed, until no float is left. Opening the popups again at
   the next change would make a float blink, and the compositor would likely close them again. A
   popup that waits for its first configuration is drawn nowhere for that frame. The popup system of
   the simulator plays a compositor that places popups late or closes them, and checks that each
   primitive is drawn once, in the window or in the popup of its float, at the right place.

## Why

GPUI and the toolkits of the desktop show menus in popups, because a menu near the edge of a small
window must be able to leave it. Composing a float in the window first, and moving it to a popup only
when it is shown, keeps one way to compose and to test: the popup is a place to show a range that
already exists, and the coordinates of its input are the ones that were tested.

## Consequences

- A float that the compositor moved is seen where the compositor put it, and clicked as if it were
  where the frame placed it. Both are the same box, so a click on what is seen is a click on the same
  element.
- A popup may only be asked to move once it has an image. One that moves before that is seen for a moment where it
  opened, and goes from there (#489).
- Popups are drawn after the window in the same turn. A popup that is not ready yet shows its last image.
- Each popup needs its own swapchain, which is the slow part the first time (ADR 0034).
