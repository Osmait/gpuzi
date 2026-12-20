# ADR 0029: what changes under the mouse

Status: accepted, 2026-12-19. Evidence: the system `hover` of the simulator.
Closes: nothing.

## Decision

1. **An element says which fill it has while the mouse is over it**, in `hovered_fill`. Transparent, which is
   the default, means that nothing changes.
2. **What is around it changes too**, as in CSS: a row stays lit while the mouse is over a button inside.
   What is drawn over something else covers it, also here.
3. **Nothing is described again.** The tree knows both fills. Only the views of what was lit and of what is
   lit now are painted again, and nothing is laid out.
4. **What is under the mouse comes from the frame that the user sees** (A3). When another frame is shown it
   is looked at again, because something else may have come under a mouse that is still.
5. **The tree may be ahead of that frame.** A node knows when it was made. One that is newer than the frame
   has taken the place of what the user sees, so it is not lit. When something that was lit goes away, what
   was around it stays lit.
6. **A frame is drawn only if something looks different.** An element may stop answering while the mouse is
   over it, such as an item of a menu that was chosen. That alone asks for nothing.

## Why

- A handler for when the mouse enters and leaves would describe the view twice for each row that the mouse
  crosses. The state of the app would also know something that no app needs to know.
- To light only the innermost one would be simpler. Then a row would go out when the mouse reaches a button
  in it, which looks like a mistake.
- An element could be known by its key, as for the focus. But then each one would need a key, and this is
  for things as small as an item of a menu.

## Consequences

- It is seen one frame after the mouse arrives, like everything that answers to input.
- A node takes 12 bytes more, and each place where a click stops 4 more.
- Only the fill. The shape of the pointer, the color of the letters and a handler for who wants more will
  come when an app needs them.
- A view with thousands of elements is painted again whole. Rows that are views of their own are not.
