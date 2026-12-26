# Plan: a UI framework in Zig, in the manner of GPUI and with TigerStyle

Version 2.5 · December 18, 2026 · Name: **gpuzi**

It brings together four sources: the research report "A GPUI for Zig: feasibility, pieces and route", the
first version of this plan, an alternative plan with two reviews by its author, and five details of a
third plan. What nobody has checked yet is in section 12.

**How to read the codes.** Each rule and each criterion has one, such as `T3` or `G1.4`, in brackets at
the place that defines it. `plan/requirements.zon` says how each one is verified, and `zig build ci`
checks it. `zig build release` lists what 1.0 still needs. Details in `docs/TESTING.md`.

## 1. What we are building

A native UI framework for Linux, written in Zig and drawn with Vulkan. It takes three ideas from GPUI:
state lives in entities outside the tree, views are described in code, and everything ends up as a few
primitives drawn by the GPU. It changes one thing at the root: **the tree is retained from the start**,
so the work of a frame depends on what changed and not on the size of the window.

**Two programs prove version 0.1:** a search tool over 3,000 records driven by keyboard, and a desktop
bar for Hyprland.

**Out of scope until 1.0:** macOS and X11, which are being tried, Windows, web, a markup language of our own
and a large widget library.

### What makes it different

The direct competitor is **gooey** (MIT). It already follows TigerStyle, uses static memory, and has
deterministic simulation and a resource inspector, so none of that sets us apart. **zui** (MIT, created
on December 7) has Vulkan and a retained scene, with good figures of its own.

| What we offer | gooey today | GPUI today |
| --- | --- | --- |
| Linux and Wayland first, with layer-shell | Started on macOS; I found no layer-shell | Has layer-shell |
| Work per frame tied to the change, checked by a test | Its documentation describes rebuilding the frame | Only with `.cached()` by hand |
| Record a real session and replay it | Simulates from a seed | Not found |
| Hot reload that keeps the state | Restarts the app; macOS only | Experimental; does not allow struct changes |
| Several windows per app | One window per app | Yes |
| Screen reader on Linux | No | Yes, with AccessKit |

## 2. Principles

They open `docs/STYLE.md` and settle proposals that collide with each other.

1. Safety, performance and developer experience, in that order. [P1]
2. Every resource has one owner and an explicit life cycle. [P2]
3. Everything has a known limit. [P3]
4. The core runs without a GPU and without a window. [P4]
5. Every simulated failure can be repeated. [P5]
6. Incremental rendering gives the same result as rebuilding everything. [P6]
7. An optimization needs a measurement before and another after. [P7]
8. The public API is simple even when the inside is not. [P8]
9. A dependency justifies its cost in writing. [P9]
10. A change includes its tests and its documentation. [P10]

## 3. Architecture

### Modules

Each layer is a module of `build.zig` that imports only the ones below. A forbidden import does not
compile. [A1]

```
app, examples, tools
        │
     runtime        connects the pieces and manages their life cycle
        │
     elements       div, text, image, list, text_input
        │
       core         entities, views, reconciliation, focus, actions, events
     ┌──┼─────────┐
  layout  text   scene
     └──┼─────────┘
      stdx          pools, arenas, geometry, PRNG

  platform  →  wayland | headless
  gpu       →  vulkan  | recorder
```

`core` knows neither Wayland nor Vulkan. Only `runtime` imports `platform` and `gpu`. [A2]

### The retained tree

The first version kept the nodes contiguous in preorder. **That was a mistake:** inserting a row at the
top shifts thousands of nodes and changes indices that other parts keep. Now:

- Each node takes a **stable position** in a pool, with a generation.
- Order is kept in **links by index** (`u32`): parent, first child and next sibling. Traversal uses
  loops, without recursion.
- Fields are split into arrays (SoA), so each traversal reads only what it uses.
- The position of a node is **relative to its parent**.
- Primitives go in **blocks per view**, each with its own offset. Moving a view or scrolling changes
  that offset, without generating the block again.

This is not free either: inserting at the start of a list that is not virtualized changes the position
of all its siblings. The exact promise is **work tied to the nodes whose result changes**.

### A frame

1. **Drain the event queue**, up to a maximum per turn [A5]. Wayland callbacks only enqueue.
2. **Resolve each input against the last presented frame** [A3] (see below), not against the one being
   prepared. gooey found this bug: a key reached a button covered by a dialog that was still visible.
3. **Run handlers**, which change entities and mark views as dirty.
4. **Describe** the dirty views in the frame arena.
5. **Reconcile** with the retained nodes and mark what changed: layout, text or paint.
6. **Lay out** up to the first ancestor whose size does not depend on the change.
7. **Paint** the dirty primitives and **publish** the frame.

If nothing is dirty, there is no frame. [A4]

**States of a frame:** under construction → prepared → submitted → presented → retired. It can also end
up discarded, for example when the size changes. Each frame has a number that ties it to its hit areas
and its resources.

Knowing when it was presented is an optional capability: `presentation-time` in Wayland or
`VK_KHR_present_wait`, which the driver of this machine announces. The main thread never blocks on it.
When neither exists, the frame callback of the compositor is the approximation.

### Publishing is all or nothing

A rejected frame changes nothing visible [A6].

Scene, hit areas, layout and resource references are published together. The transaction covers the
whole frame, because the layout of one view also affects its ancestors.

| Step | What it does | Can it fail? |
| --- | --- | --- |
| `prepare` | Describe views, process text, prepare glyphs | Yes |
| `validate` | Count what `commit` will do, in the same order, and check that it fits | Yes |
| `commit` | Free first, reserve afterwards, write | No: it returns `void` |

`prepare` and `validate` change nothing visible, so there is nothing to undo. The pools are ours: what
`validate` counted is still free in `commit`. Proven in S3+S8; details in ADR 0001.

When a budget runs out [A7]:

- A warning names the pool, its capacity, the amount requested and the view. In Debug it also stops.
- It is not tried again until something changes, so the failure does not repeat on every frame.
- The state changes of the app **are kept**. The model may be ahead of the screen, and for that reason
  an event on an entity already destroyed is dropped and counted.

### The state of the app

First version: no state may contain pointers. That was too strict. The second kept the data elsewhere and
a handle in the view, and did not pass S7. This one did (ADR 0005):

| Category | Rule | What we get |
| --- | --- | --- |
| Engine | Indices and handles, never pointers | Direct copies and comparisons |
| View state, by default | No pointers, checked at compile time | Direct copy with the same schema and restorable resources. If the schema changes, explicit migration |
| App data, declared beside the state | Its own memory, owned by the entity. A handle only names another entity | Full freedom. Time travel only if they define `snapshot` and `restore` |

Having no pointers is not enough to restore: a handle may name an external resource that no longer
exists, and the format may change between versions. Each recording carries a version and is validated
when loaded. [A8]

### GPU resources

| Resource | Rule |
| --- | --- |
| Instance buffers | One per frame in flight, in GPU memory where it can be mapped; reused when its fence completes [A9] |
| Glyph atlas | A glyph used by a frame in flight is not evicted [A10] |
| Textures | Deferred destruction queue, with a limit [A11] |
| Swapchain | Recreated without destroying the previous one until the GPU releases it; size zero = do not draw [A12] |
| Hit areas | They belong to the presented frame, not to the one being prepared |
| Lost device | Recoverable error: recreate everything from the retained scene [A13] |

### Input overload [A14]

Consecutive mouse moves are merged. The queue reserves room for closing the window and releasing keys.
If it still fills up, capture and composition are cancelled, the keyboard state is reset and the loss
stays in the recording.

### Decisions and who closes them

Each one will be an ADR in `docs/adr/`.

| # | Decision | State |
| --- | --- | --- |
| 1 [D1] | Invalidate per view, with marks per node | **Confirmed by S3** (ADR 0001) |
| 2 [D2] | Nodes with a stable position and links by index | **Confirmed by S3** (ADR 0001) |
| 3 [D3] | State without pointers by default, with an explicit way out | **Confirmed by S7**, with a change (ADR 0005) |
| 4 [D4] | A single pipeline with a `kind` field per instance | **Confirmed by S2**, with 64-byte instances (ADR 0004) |
| 5 [D5] | Memory reserved at startup, with `Limits` per app | Taken |
| 6 [D6] | Clock, input, tasks and chance enter through a single queue | Taken |
| 7 [D7] | Handler = function + entity + `u64` argument | S4 examines how it survives a reload |
| 8 [D8] | Bindings generated at compile time | **Confirmed by S5** (ADR 0002) |
| 9 [D9] | Our own incremental flex engine | Taken |
| 10 [D10] | All-or-nothing publishing, counting before changing | **Confirmed by S8** (ADR 0001) |

### Pacing

The Wayland frame callback sets the pace, never the swapchain, with at most two pending frames [A15].
It comes from S1 (ADR 0002).

### Estimated budget

Worked out by hand for a large window, not measured:

| Resource | Count | Memory |
| --- | --- | --- |
| Nodes, as measured in phase 2 | 16,384 × 332 B | 5.2 MiB |
| Primitives | 65,536 × 64 B × 3 frames in flight | 12 MiB |
| Glyph atlas | 2048 × 2048, 1 byte | 4 MiB |
| Color atlas | 1024 × 1024, 4 bytes | 4 MiB |

At 165 Hz a frame lasts 6.06 ms. The goal of 1 ms of core CPU uses a sixth of it.
CPU and GPU work in parallel and each has that limit, but meeting it does not guarantee 165 fps: that
also depends on the compositor. So fps and cadence are published without being a criterion.

## 4. TigerStyle from the first commit

`docs/STYLE.md` starts from Hyprhand's, and `tools/tidy.zig` from the base in Upkeep.

**Checked by a tool**, with a sample that passes and another that fails for each rule:

- `zig fmt` [T1], 100 columns [T2] and 70 lines per function [T3].
- `snake_case` in functions and files [T4].
- No direct recursion [T5], no silent `catch {}` [T6] and no `usize` in our own structs [T7].
- Every `TODO` carries an issue number [T8].
- `std.debug.assert` is forbidden, in favor of `stdx.assert` [T9].
- `@setFloatMode(.optimized)` is forbidden: it changes results, and a recording would no longer replay
  the same [T10].
- Deterministic layers do not touch the clock, threads, files, the system or memory addresses [T11].
- Every file is used from somewhere [T12].

**Checked in review**, because no tool can judge it:

- Two useful assertions per function on average, and on both sides of each boundary [T13].
- Units at the end of the name (`latency_ms_max`) and comments that explain the reason [T14].
- `options: struct` when two arguments could be confused [T15].

### Assertion, panic or error

`std.debug.assert` becomes undefined behavior in ReleaseFast when the condition fails, and a library
does not control the mode it is compiled in. So the project uses **`stdx.assert`, our own and active in
every mode**: on failure it ends with `@panic`. It is removed only in a specific loop, with a
measurement that justifies it and a comment in place [T16].

| Situation | Treatment |
| --- | --- |
| Broken internal invariant | `stdx.assert` |
| Wrong use detectable at compile time, such as a shortcut to an action that does not exist | `@compileError` [T17] |
| Wrong use of the API at run time, such as leasing an entity twice | `@panic` in every mode, with a message that names the entity and the cause [T18] |
| Handle to an entity already destroyed | Optional result: it is a normal situation [T19] |
| Compositor, fonts, files, clipboard, GPU | Error or validation |
| Budget exhausted | The previous frame is kept |

The double lease does not return an error on purpose. That would force a `try` on every access to the
state for something the programmer cannot solve at run time.

No external input may cause a panic by itself. The simulator checks it. [T20]

### Other adaptations

- **Memory.** Our own code does not allocate after `init`; an allocator with phases verifies it [T21].
  FreeType receives an allocator of ours. HarfBuzz, the driver and recreating the swapchain are written
  exceptions, with an owner, a limit and a test.
- **Dependencies.** Closed list [T22]: libwayland-client, xkbcommon, Vulkan, HarfBuzz, FreeType and
  Fontconfig from the system, plus the binding generators pinned by hash. PipeWire is opened only by an app
  that shows the screen of others, and nothing needs it to build (ADR 0133). So are libxcb,
  libxkbcommon-x11 and libxcb-cursor where there is no Wayland (ADR 0134). Only a build for Windows gets
  the source of FreeType and HarfBuzz, pinned by hash (ADR 0141). Segmentation and bidirectional
  text: an ADR in phase 3, between a library and our own tables.
- **Tools in Zig**, with no Bash or Python scripts in the repository [T23].

## 5. How it is tested

| What | When |
| --- | --- |
| Unit tests in Debug and ReleaseSafe, with the limit empty, exact and exceeded [K1] | Every change |
| Layout against the Taffy cases; Unicode against the files of UAX #9, #14 and #29 [K2] | Every change |
| Simulator with fixed seeds: incremental = complete, valid focus, no stale handles [K3] | Every change |
| Simulator with random seeds [K4] | Every night |
| Failure of each allocation of `init`, and of calls to C and the GPU with doubles [K5] | Every change |
| Reference images with software Vulkan and pinned fonts [K6] | Every change |
| External project that installs the package and compiles [K7] | Every change |
| Real app in an isolated Hyprland session, and another in a second compositor [K8] | Before each version |

The simulator uses its own seeds, like TigerBeetle. Each failure prints its seed and commit, and **is
reduced by itself: removing any event would make it stop failing** [K9]. That sequence is kept as a
regression test.

**Comparing with a rebuild is not enough.** They share code, so they repeat the same mistakes: in S3 a
color that was never written went unnoticed. The simulator also compares the scene with the model of the
app, through independent code. Faults are also injected on purpose to check that it detects them [K10].

**Two levels of determinism:**

- **Strict:** the same binary, configuration, resources and input order give the same state and the same
  scene. Serialized logical values are compared, never the bytes of the structs [K11].
- **Logical:** between compatible environments, the observable behavior of the app is kept.

Pixels are always compared with a documented tolerance. [K12]

**Recordings.** Recording a real session is turned on by hand. The clipboard and sensitive fields are
never stored [K13]. Only synthetic data enters the repository. No external pull request runs on the
personal machine of a maintainer.

### Measurement protocol [K14]

- ReleaseFast, 1920 × 1080, scale 1× and then fractional.
- Five runs per variant, 5 s of warm-up and 30 s of capture, alternating the order.
- Raw data, p50 and p99, hardware, driver, compositor, Zig version and commit are published.
- Comparing with another framework requires the same app, machine and protocol.
- The results in which we lose are published too.

## 6. Phase 0: experiments

Throwaway code in the `phase-0` branch, which is not merged and is seen in `experiments/`. What stays is
the ADR. **The criteria are fixed here, before measuring.**

| Experiment | Priority | Question | Accepted if |
| --- | --- | --- | --- |
| **S1 window ✔** [S1] | Critical | Does it resize well on Hyprland with NVIDIA? | No flicker and no validation errors |
| **S2 pipeline ✔** [S2] | High | A single one or one per primitive, with 33,000 instances? | Chosen by CPU and GPU |
| **S3 invalidation ✔** [S3] | Critical | Does the cost depend on the change? | With the transaction active, changing one row costs at most twice as much with 3,000 as with 100 |
| S4 hot reload [S4] | Exploratory | What happens to the function pointers stored in the nodes? | The handler works after reloading a `.so` |
| **S5 bindings ✔** [S5] | Critical | Do vulkan-zig and zig-wayland work with 0.17.1? | They compile and open a window |
| S6 reference [S6] | Informative | How much CPU do gooey, GPUI and zui spend on updating the interface? | Reproducible table |
| **S7 state ✔** [S7] | High | Is the rule without pointers comfortable? | The three cases are written without detours compared with the same version with slices |
| **S8 transactions ✔** [S8] | Critical | Can a frame be recovered without copying the tree? | A rejected frame does not change the scene or leak |

**S1 passes with a known limit:** there are no validation errors and the content does not flicker, but
the right and bottom edges lag a few pixels during a resize, much like in GTK.

**S2 needed two rounds.** One pipeline lost with 96 bytes per instance in the memory of the machine. It
passes with 64 bytes in GPU memory: at most 0.04 ms slower on the GPU and 0.23 ms on the CPU.

**S7 needed two designs.** Keeping the data of a view behind a handle cost 29% more lines in the list. With
the data beside the state the three cases pass.

**S3 and S8 are done and pass.** They share code in `experiments/s3_s8_update/`.

| Update, p50 | 100 rows | 3,000 rows | 10,000 rows |
| --- | --- | --- | --- |
| Change a color or a text | 180 ns | 200 ns | 210 ns |
| Scroll a virtualized list | 430 ns | 430 ns | 430 ns |
| Insert at the start, not virtualized | 0.73 µs | 16 µs | 53 µs |
| Change the width of the column | 4.9 µs | 161 µs | 541 µs |
| Rebuild everything | 15 µs | 495 µs | 1.65 ms |

The ratio is 1.11 at p50 and at most 1.43 at p99, against the limit of 2. These are times of the
algorithm with simulated text and layout and without a GPU: they show how it grows, **not how it
compares with other frameworks**.

**S6 compares only the CPU of updating the interface**, with 3,000 rows at rest, initial construction,
changing one row and scrolling. If a framework does not allow that time to be isolated, it is published
separately. The full comparison arrives in phase 5.

**S7 uses three cases without a window:** a form with variable texts, a list of 100,000 external records
and an HTTP request that arrives when the view no longer exists. An editor, an image viewer and more are
tried with the real framework.

**S4 does not block.** It is done now because it affects how handlers are stored.

### What we do with the result

| Result | Action |
| --- | --- |
| The criteria are met | Continue to phase 1 |
| A critical experiment fails for an identified cause | Redesign and repeat, **twice at most** |
| It still fails | Rethink the project or contribute to gooey |

## 7. Phases and versions

The phases are over: what they had to build is there. The table stays because each criterion is still
checked, or still waits for 1.0. The pages of `docs/phases/` and the estimates of `docs/budgets/` stay as
history. From here on the checks guard the code, and not the plan (ADR 0144):

- **An error leaves something behind [F1].** `tests/bugs.zon` has each one that was fixed since 0.8.0, with what
  would notice it if it came back and where else it was looked for.
- **Whole apps are used at random [F2],** because most errors were between two parts that were right alone.
- **Nothing that an app says can end it [F3],** however absurd.
- **What things cost has a limit [F4]** in instructions and in memory, that any computer can check.
- **Code that is hard to change is an error [F5]:** a function that nobody uses, the same code twice, a file
  that is too long.

**What 1.0 still needs** is what no machine can say, and `zig build release` lists it: a bar and an app in use
every day, a measurement on a quiet computer, somebody who hears the gallery with Orca, two apps, one of them
by somebody else, two versions in a row that break nothing, and the repository in public.

| Phase | Delivers | Criterion to close it |
| --- | --- | --- |
| 1 · Window and scene | CI, `tidy`, ADR, window, rectangles, shadows, clipping | Zero validation warnings [G1.1], visual corruption [G1.2] and leaks [G1.3]; with 1,000 rectangles, CPU [G1.4] and GPU [G1.5] below 6.06 ms at p99, each one |
| 2 · Retained core | Entities, reconciliation, flex, event queue, simulator | Incremental = complete over 10 million simulated events [G2.1]; zero allocations after `init` [G2.2] |
| 3 · Text → **0.1-alpha** | Shaping, atlas, fallback fonts, emoji, bidirectional, line breaking | "tiếng Việt", "مرحبا" and a line that mixes them look right [G3.1]; counter installed from an external project [G3.2] |
| 4 · Interaction → **0.1** | Focus, actions and shortcuts validated at compile time, text field, dead keys, clipboard, scroll, virtualized list, experimental layer-shell | The search tool is used entirely by keyboard [G4.1]; the bar works daily on the maintainer's desktop [G4.2] |
| 5 · Measurement → **0.2** | IME, undo, record and replay, gui-bench and the 9 GPUI scenarios | p99 below 1 ms of CPU in cursor and scroll with 3,000 rows, or the gap published and explained [G5.1] |
| 6 · Widgets → **0.3** | Images, controls, popups, pointer shapes, animation, lines and rotation, text area | A gallery of every control is used only with the keyboard and only with the mouse, and looks right in the reference images [G6.1] |
| 7 · Desktop → **0.4** | Several windows; the main screen of Upkeep ported | Upkeep in daily use with gpuzi [G7.1] |
| 8 · Features → **0.5** | The other mouse buttons, menus and tooltips, text of several styles, scroll on both axes, control of the window, richer fills, grid, SVG | An editor of notes with menus, styled text and a title bar of its own is used only with the keyboard and only with the mouse, and looks right in the reference images [G8.1] |
| 9 · Integration → **0.6** | AT-SPI with Orca, portals, drag and drop between apps, notifications, pictures in the clipboard, touch | Orca reads the gallery and its controls answer to it, and a file goes from a file manager to an app of gpuzi and back [G9.1] |
| 10 · Content → **0.7** | Lists with rows of any height, free drawing, JPEG, WebP and GIF | A chat with long messages, a chart and photos is used only with the keyboard and only with the mouse, and looks right in the reference images [G10.1] |
| 11 · Tools → **0.8** | Memory per view, inspector with the origin in the code, hot reload, time travel | Reproduce a failure, fix it and see the fix without losing the session [G11.1] |
| 12 · Road to **1.0** | Measurement and tuning, documentation, stable API | Two real apps in use, one by somebody else [G12.1]; two versions in a row without breaking the API [G12.2]; **public repository** [G12.3] |

Notes:

- Role, name and accessible state were meant to be in the API from phase 4. They were left out, and
  come with AT-SPI in phase 9.
- Layer-shell in 0.1 is a single surface. If it delays the search tool, it moves to 0.2.
- Dead keys are in 0.1 because "á" cannot be typed without them. xkbcommon resolves them.
- Hot reload compares the fingerprint of the structs but does not trust it alone: it requires an ABI
  version and explicit migration, and keeps the previous version if loading fails.
- Phase 10 was added on 2026-12-22, after comparing gpuzi with the code of GPUI 0.3.0 (ADR 0058). The
  tools and the road to 1.0 moved one more number, and so did their codes.
- Phases 8 and 9 were added on 2026-12-21, so that every feature comes before the tools (ADR 0042). The
  tools and the road to 1.0 moved two numbers, and so did their codes.
- Phase 6 was added on 2026-12-20, before the desktop, because porting Upkeep needs it (ADR 0036). The
  later phases moved one number, and so did their codes.

### Phase 6: widgets

What an app needs and phase 5 did not have. Seven controls are not the large widget library that is
out of scope until 1.0: they are the ones that nearly every app draws.

- **Images [U1].** PNG decoded in Zig with `std.compress.flate`, with no new library, and icons found
  by name and size with the freedesktop rules. SVG came later, in phase 8 (ADR 0049).
- **Controls [U2].** Button, checkbox, switch, radio, progress bar, slider and select, built in
  `elements` with the public interface only, each with its role and its keys.
- **Popups [U3].** Menus, the list of a select and tooltips in `xdg_popup` surfaces, which may leave the
  window. A click outside closes them.
- **Pointer shapes [U4].** Each element may say the shape of the pointer over it, through
  `wp_cursor_shape_v1`, and the arrow when the compositor lacks it.
- **Animation [U5].** Transitions of fill, opacity and position, paced by the frame callback. Their time
  comes through the queue, so a replay shows the same frames, and the window sleeps when nothing moves.
- **Lines and rotation [U6].** A line of many points for charts, and a turn for any box.
- **Text area [U7].** The editor with many lines, with the same undo, input methods and selection.

Drag and drop between apps waits for phase 9, with the portals.

### Phase 7: desktop

- **Several windows [U9].** Several windows in one app (up to four, and up to 16 since W2), which share one
  connection and one store (ADR 0041). Each one gets only its own input, a change reaches every window that
  shows it, and a window at rest asks for no frame. Added on 2026-12-21, as the maintainer agreed.

### Phase 8: features

What an ordinary app needs and gpuzi does not have. It comes before the tools, which show and reload
what the public interface has (ADR 0042).

- **The other mouse buttons [U10].** An element may answer to the right and the middle button, and knows
  where it was pressed.
- **Menus and tooltips [U11].** Built in `elements` over the popups of U3: a menu under a button or where
  the right button was pressed, with separators, shortcuts, disabled entries and submenus, and a short
  text that appears when the pointer rests.
- **Text of several styles [U12].** Weight, slant, color, underline, family and size may change inside a
  paragraph, a part of it may be clicked, and a text that does not fit may end in an ellipsis.
- **Scroll on both axes [U13].** Also with a bar that can be dragged.
- **Control of the window [U14].** Maximize, minimize, full screen, smallest size and a title that
  changes. The app draws its own title bar where the compositor draws none, and it moves and resizes the
  window.
- **Fills [U15].** Gradients, a radius for each corner and a border for each side.
- **Grid [U16].** Rows and columns in the layout engine, compared with a browser as flex was.
- **SVG [U17].** Icons and simple drawings, with a reader of our own (ADR 0049). What it does not draw is
  refused, and never drawn by halves.

### Phase 9: integration

What an app shares with the rest of the desktop.

- **Screen readers [U18].** AT-SPI, and the role, the name and the state of each element that it needs.
- **Portals [U19].** The dialogs to open and save files, opening a link, and the light or dark preference.
- **Drag and drop between apps [U8].**
- **Notifications [U20].**
- **Pictures in the clipboard [U21].**
- **Touch [U22].** A finger clicks, scrolls and drags.

### Phase 10: content

What GPUI draws and gpuzi does not (ADR 0058). Without it there is no good chat, chart or viewer of photos.

- **Rows of any height [U23].** A list whose rows are as tall as what they have, which only describes and
  measures the ones that are seen. It may stay at its end while it grows, and it does not jump when rows
  come before the ones that are seen.
- **Free drawing [U24].** Shapes made of lines and curves, filled or as a line, with smooth edges at any
  size.
- **Photos [U25].** JPEG, WebP and GIF, the last two also when they move, with readers of our own.

### Phase 11: tools

For who writes an app (ADR 0062). An app that does not ask for them pays nothing.

- **Inspector [X1].** Pointing at something in the window says which line of the code made it, inside of what
  it is, how large it is and why.
- **Memory of each view [X2].** How much of each limit a view takes, and the ones that take most.
- **Loading the code again [X3].** The window stays open with its state while its code changes. A build that
  fails, or whose state has another layout, leaves the old one running.
- **Going back in time [X4].** Any moment of a recorded session can be seen again, and the app can go on from
  there.

### Phase 12: what has to be put right first

What phase 10 left (ADR 0062). It comes before the tuning of the rest.

- **A line of 4,096 points [V1]** is drawn for the first time in less than 0.5 ms. It took 0.69.
- **Photos [V2]** have round corners when their element has them, and are smooth when they are shown larger
  than they are.
- **Profiles of color [V3].** A photo that says how its colors are measured is seen with the right ones.
- **A long text [V4]** of 2,000 lines answers to each letter in less than 1 ms. It took 20.

And before the API is stable (ADR 0081):

- **An interface for other systems [V5].** What is only of Linux has a place of its own in the API, so that
  Windows and macOS can come after 1.0 without breaking an app.

And what an app with GPUI 0.3.0 can do and one with gpuzi cannot, on Linux and on a Mac (ADR 0122):

- **Shortcuts of the person [W1].** An app reads them from a text while it runs, says what is wrong with them,
  and changes the ones that it has. Its menus show the new ones.
- **Windows of any kind [W2].** Up to 16 in one app. Any of them may be a part of the desktop, as a bar is, and
  change its place while it is open. An app may give a window another size, and let the clicks go through it.
- **More kinds of images [W3].** BMP, TIFF, ICO and PNM, with readers of our own.
- **Springs, patterns and pictures that move [W4].** A transition may end as a spring does, a fill may be of
  stripes or squares, and an image may be drawn larger, smaller or beside its place without another layout.
- **Details of a window [W5].** It has its own icon, and it draws less often while nobody writes in it or the
  computer saves power, if the app wants so.
- **The screen of a window [W6]**, where the system lets an app choose it, and changing whether a window lets
  the desktop through while it is open (ADR 0128).
- **How hard a trackpad is pressed [W7]**, where the system says it, which is a Mac (ADR 0129).
- **Videos [W8].** The frames of a decoder, a camera or a screen in an element, which changes without describing
  the view again. On a Mac they may come straight from the GPU (ADR 0130).
- **Views of AppKit [W9]** where an element keeps their place, on a Mac (ADR 0131).
- **The colors of Display P3 [W10]**, for an app that asks for them. Its files, emoji and videos look as they did
  (ADR 0132).
- **The screen of others [W11].** The person chooses a screen or a window of another program in the dialog of the
  desktop, and an element shows it as a video (ADR 0133).
- **X11 [W12]**, where there is no Wayland. It is being tried, as macOS is (ADR 0134).
- **An app without a window [W13]**, with its icon in the tray and keys that it hears in any app (ADR 0139). It may
  ask to be one process, and then the first one gets what the others were given (ADR 0138).

### After 1.0

Nothing of 1.0 waits for them (ADR 0122):

- **Windows, macOS and X11 as systems that 1.0 promises** (ADR 0081). The three are being tried. What Windows
  still lacks is in ADR 0141.

## 8. Open source project

- **License: Apache 2.0**, like GPUI and TigerBeetle [R1].
- **Code by others:** it is studied, but not copied without attribution in `THIRD_PARTY_NOTICES.md` [R2].
- **Language:** everything in the repository is in English: code, commits, documentation and this
  plan [R3].
- **Changes:** small pull requests, linear history, messages with the reason. An architecture decision
  carries an ADR [R4].
- **CI:** `zig build ci` does the same locally and on GitHub, where several computers share it. Actions
  pinned by SHA and minimal permissions [R5].
- **Zig:** only the stable version, today 0.17.1 [R6].
- **Versions 0.x:** breaking changes go in minor versions and with a migration guide [R7].

The documentation grows with the code, and [docs/README.md](docs/README.md) says what each document is
for. The files for whoever arrives from outside were written when the features were there.

```
gpuzi/
├── build.zig  build.zig.zon  README.md  LICENSE  CHANGELOG.md  AGENTS.md
├── CONTRIBUTING.md  SECURITY.md  CODE_OF_CONDUCT.md  THIRD_PARTY_NOTICES.md
├── PLAN.md    plan/  requirements.zon  layers.zon
├── docs/      README.md  guide/  STYLE.md  ARCHITECTURE.md  TESTING.md  BENCHMARKS.md
│              migrating.md  api.txt  adr/  budgets/  phases/  macos/
├── evidence/  measurements and statements that close criteria
├── src/       stdx/  layout/  text/  scene/  core/  elements/  runtime/
│              platform/  gpu/  simulator/  gpuzi.zig
├── tools/     tidy, plan verifier, test runner, fault injector
├── shaders/   GLSL and its SPIR-V; CI checks that they match
├── examples/  notes  gallery  chat  search  windows  bar  guide/
├── tests/     external_consumer/  golden/  whole_app/  faults.zon  bugs.zon
└── bench/
```

## 9. Risks

| Risk | Early sign | Response |
| --- | --- | --- |
| Reconciliation is more complex than expected | Repeated simulator failures in phase 2 | Do not move on to text until it passes |
| gooey or zui fill the same gap | They publish layer-shell or session recording | Review the scope when closing each phase |
| The rule without pointers gets in the way | Complaints in the first real apps | Change the default before publishing the API |
| Flicker with NVIDIA and Wayland | S1 | Try Mesa as well before blaming the code |
| Text takes longer | Phase 3 grows | Close the alpha with Latin and Vietnamese; the rest, before 0.1 |
| Each Zig version breaks code | Changes like those of 0.16 and 0.17 | Only stable versions and few dependencies |

## 10. First pull requests

All of them are done. This is the order that was planned after phase 0:

1. Minimal package, external project that consumes it, license, README and STYLE.
2. `tidy.zig`, with invalid samples that must fail, and CI.
3. `stdx`: our own `assert`, pool with generations, arena with a limit, allocator with phases, PRNG.
4. ADRs with the results of phase 0.
5. `platform` contract, injectable clock, event queue and backend without a window.
6. Wayland window: configure, scale and close without leaks.
7. Vulkan: background color, recreating the swapchain, size zero and closing with pending work.
8. Rectangles, clipping and the first reference image.

## 11. Open decisions

1. **Who writes the framework code?** [O1] Decided: the assistant writes all of it, and explains each
   phase with a page when it closes (ADR 0006).
2. **Name, license and when to publish.** [O2] Decided: gpuzi, Apache 2.0 (ADR 0009), and public at
   the end of the plan (ADR 0026). No repository with the name was found on GitHub, nor a package in Arch
   or the AUR; trademarks and domains were not searched.

## 12. What nobody has checked

This was written before phase 1, and is kept to show what the plan started from. What was measured since
is in [docs/BENCHMARKS.md](docs/BENCHMARKS.md).

- gooey, GPUI, zui and zig-uikit were neither compiled nor measured. What is said comes from their code
  and documentation. The figures for zui are its author's.
- S1 has not run with fractional scale, on Mesa, or while moving from one monitor to another.
- gui-bench is known only through the README of zui (S6).
- S2 ran on a single GPU, with two kinds of primitive and no real text.
- Nobody besides the author has written code with the state rule of S7.
- S3 and S8 do not include real text, a real flex engine, uploads to the GPU, or pools fragmented by
  long use. The geometry was only compared with the rebuild.
- **Tried with 0.17.1:** checking pointers at compile time, handles with generations, restoring a pool
  by copying it, and that the five C libraries for text and platform link.
- This machine lacks `vulkan-headers` (not needed: `vk.xml` is pinned) and `vulkan-swrast`.
