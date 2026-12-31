# ADR 0150: a frame that changes nothing is not shown

Status: accepted

Closes: nothing.

It extends point 2 of ADR 0149 to every system, and changes when an image is asked for (ADR 0083).

## Decision

1. **The loop knows what is on the screen.** `ShownScene` has two scenes that take turns: what the app draws,
   and what the last frame that was accepted had. `Damage` compares them.
2. **A frame that would change nothing is not sent.** The app hears that it was taken, because the screen shows
   it. Only a frame that the app itself asked for may be left out: one for a new size, a new backdrop, a popup, a
   picture or a frame that was lost is always sent. So is one of an app that moves something, because it goes with
   the screen.
3. **When the scene is the same and all of it had arrived, it is not even painted.** `Ui` answers `Wish.same`. It
   does not when there is a video, an image that moves, a float, the inspector, or something that did not fit.
4. **Nobody says when the next one is, so there is a limit:** eight frames of these in 16 ms. After them the app
   waits for the end of that time, whoever asks.
5. **The compositor hears which part changed,** with `VK_KHR_incremental_present` where the driver has it. When the
   compositor has not answered yet for the last frame, that one may never have been seen, and what it changed is
   told again. After an image that was refused or a device that was lost, everything is.
6. **An image is asked for after the app draws,** because a frame that changes nothing needs none. Only when the
   last one was late is it asked for before, and then that frame is sent anyway: nothing else gives an image back.

## Why

An app hears much that nobody sees. While somebody else writes in a chat, a chat app hears each word, and what
changes is in a page that is not open. Of its frames, in windows of 1,280 x 800:

| | Frames | That change nothing | Area that changes, on average |
| --- | ---: | ---: | ---: |
| A message that is being written | 172 | 74 % | under 0.1 % |
| Another chat | 31 | 39 % | 29 % |
| A key | 78 | 3 % | 0.1 % |
| The mouse over a list | | 0 % | 2 % |
| Scrolling | | 0 % | 27 % |

The same message with each part of this, the median of three runs of 4 seconds on a computer that other programs
were using. So the instructions say more than the rest:

| | Before | Not sent | Not painted either |
| --- | ---: | ---: | ---: |
| Instructions | 113 M | 123 M | 72 M |
| Cycles | 338 M | 271 M | 116 M |
| Cache misses | 4.4 M | 3.5 M | 3.1 M |

A driver that hears which part changed tells it to the compositor (`wl_surface.damage_buffer`), and Hyprland took 10
to 15 % fewer instructions to show the window.

## Consequences

- `App.frame_count` of a test counts the frames that the screen got. `same_count` counts the others.
- Comparing costs little next to painting, and it is done also in the frames that change something.
- The whole window is still drawn by the graphics card on Linux and Windows, which costs the processor nothing:
  its commands are kept (ADR 0076).
- A recording says which frames were left as they were, so its version is 13 (ADR 0027).
- A device that was lost counts as a screen that nobody knows, also when the frame itself finds it out.
- Whoever adds something that is painted from more than its shape says it in `Ui.settles`, or it would stay as it
  was. A whole app that is used at random is compared with one whose views are all described again.
- Drawing only the part that changes was tried on Linux on 2026-12-29, and it is not worth it. The card takes 27 µs
  and not 65 to scroll that app, but the commands have to be recorded again for each part (ADR 0076), and the main
  thread takes from 1 % (scrolling) to 8 % (writing) more cycles.
- Where the desktop has no explicit synchronization, the driver of NVIDIA waits for the card inside of
  `vkQueuePresentKHR`, up to 5 ms, though the card says that it draws for less than 0.5. Drawing less does not make
  that much shorter, and GPUI waits in the same place. With `wp_linux_drm_syncobj_manager_v1`, 99 of 100 frames of
  that app take less than 0.8 ms.
