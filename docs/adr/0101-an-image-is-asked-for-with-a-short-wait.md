# ADR 0101: an image is asked for with a short wait

Status: accepted, 2026-12-24. Changes how ADR 0094 asks for the images of a popup. Evidence: the tests of
`tests/faults`, with a driver that hears the compositor only while it waits.
Closes: nothing.

## Decision

Whoever asks for an image of a swapchain without wanting to wait for it waits 100 us at most
(`Swapchain.ask_ns`), and never zero. It is so for a popup, and for a window whose last image was late.

## Why

- With the driver of NVIDIA, `vkAcquireNextImageKHR` with a wait of zero does not read what the compositor
  sent. It says that no image is free, also when all of them are.
- A popup showed its four images and then nothing else. A menu that is open for a while, such as a list of
  tasks that go on, kept showing the first state of them, without the row under the mouse or a button that
  was pressed.
- A window would stop in the same way after one image that came later than a second.
- It was measured in a session of Hyprland: with 0 or 1 ns a popup got 4 images, and with 10 us it got as many
  as the window. 100 us leaves room for a slower computer.

## Consequences

- A popup that nobody sees costs 100 us in each frame of its window, in the thread of the app.
- The driver of the tests is deaf in the same way, so a wait of zero fails there.
