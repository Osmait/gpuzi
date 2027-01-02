# Changelog

What each version brought, the newest first. What an app has to change is in
[docs/migrating.md](docs/migrating.md), and the reasons are in the [decision records](docs/adr).

Until 1.0, a new middle number may break an app and a new last number never does.

## Not in a version yet

**Added**

- `Text.Style.letter_spacing` puts space between the letters of a text, or takes some away.
- `Context.notice_access` says whether the desktop shows the notices of the app, so that it can tell a person who
  waits for one that will not come. The app asks for it with `.hears_notice_access = true`.
- `Context.set_badge` shows a count on the app icon on macOS and on Linux docks that support it.
- `Notice.sound` lets an app ask for a short system sound or for silence.
- The guide has a whole window without a strip for its title, with the three buttons of a Mac inside of its side bar.
- `Pen.box` paints a box of one color in a drawing, for thousands of them (ADR 0156). A heat map of 14,400 tiles takes
  0.7 ms for a frame, and 3.1 with an element for each one.
- `on_too_long` of a `TextField` and a `TextArea`: the app hears that what was written or pasted did not fit.
- `on_swipe` hears two fingers that slide to a side on a touchpad, with how far and how fast, until they go up. For a side
  bar that follows them (ADR 0163).
- A shortcut of two keys whose first one does nothing alone waits for the second one without a limit, as the prefix of a
  terminal multiplexer does. `Context.first_key` says which one waits.
- `reserve`, `reserve_aligned` and `release`: what an app reserves for its own limits takes memory only when it is
  used, also in a `safe` build.

**Faster**

- A `safe` build takes the memory that it uses and not the one of its limits. A chat app went from 585 to 74 MB.
- On a Mac the first start of an app takes 0.16 s less: its shader is no longer compiled as the newest version of the
  language, which takes the system twice as long.
- An app is seen sooner: the fonts of the computer are looked for while the window opens, and on a Mac the first
  frame is drawn before the system does its own work.
- While something moves, the main thread wakes up for what happens and not each millisecond.
- Going down in a list whose rows have any height, a frame brings the rows that it lacks and not a whole window of the
  lowest ones. The slowest frame of a chat went from 1.8 to 0.7 ms.
- On a Mac each window takes 3 MB less, and each menu that is open some 5 MB less: the shapes have the room that a frame
  needs, and not the one of all that there may be.
- On a Mac each window takes 5 MB less: its atlases start with 512 rows and become taller when they need it, as on the
  other systems (ADR 0160).
- On a Mac a window paints only what changed, and gives back the memory of the images that are not seen while
  nothing moves: a chat app at rest went from 97 to 68 MB. A late frame no longer leaves the next ones one refresh
  behind.
- A frame that would show what is on the screen already is not painted nor sent, and the desktop hears which part of
  a window changed. While somebody writes in a chat that is not open, a chat app takes 36 % fewer instructions.
- On a Mac the main thread is no longer put to sleep and woken up in each turn of the loop, and new letters no
  longer make the driver reserve 64 MB.
- A view that changes or moves where nobody sees it, such as a row that is scrolled out, no longer makes the whole
  window be put together again.
- On Linux and Windows the main thread no longer waits for a graphics card that rests. Going to another chat in a
  chat app takes 16 % fewer cycles, and so does writing.
- A view that asks for the size of each of its rows is gone through twice at most, and not once for each row.
- An element is noted where it stays, instead of being copied there twice, and a text that is cut keeps its ellipsis
  instead of asking the font for it in each frame. Sorting a table takes 5 % fewer instructions.
- A video takes memory for what it shows and not for its whole room: one page of an app, 20 MB less.
- The list of what hears the keyboard is made again only when something in it changes, and the focus is not looked for
  from its start in each event. Scrolling a table takes 4 % fewer instructions.
- A button that comes or goes does not paint again the views after it (ADR 0153). In a chat app, the mouse over its
  side bar takes 10 % fewer cycles.
- What is known already is written once, where it stays (ADR 0154): letters, styles, and the list of what hears the
  keyboard. In a chat app, the mouse over its side bar takes 13 % fewer cycles, and scrolling a chat 5 % fewer.
- Where somebody writes is looked for when something changed, and not in each turn of the loop.
- A shape that moves inside of its drawing is not worked out again, and each one costs what it takes and not what the
  drawing does (ADR 0155). Moving a map of 3,000 curves takes 0.3 ms for a frame instead of 7.8.
- A line is drawn by samples and not by its edges (ADR 0157), and several threads work out the shapes of a frame with
  very many of them (ADR 0158). Twelve charts of 1,300 points that change in each frame take 3.3 ms, and 8.4 with one
  thread.
- On a graphics card with its own memory, long lines that change in each frame are worked out there (ADR 0161). Twelve
  moving charts take 37 % of a core instead of 57, and 2.5 ms for a frame instead of 3.3.
- In Wayland, the first image of a window does not wait for the graphics card (ADR 0159). An app is seen 65 to 115 ms
  after it starts, and 195 to 290 before.
- In Linux and Windows, what holds letters and pictures in the graphics card starts small and becomes taller when it is
  needed (ADR 0160). A page of photos takes 53 MB there instead of 112, and any app some 5 MB less.
- A photo is made as large as its place six times faster. The slowest frames of a page of photos that is scrolled take
  0.9 ms instead of 1.8.
- On a Mac a window that shows no video uses 8 MB less.
- On a Mac an app opens the graphics card while the system makes its window, so it starts sooner, above all the first time.
- On a Mac the graphics card takes from 8 to 35% less for each frame, and half as much for a chat that scrolls.

**Fixed**

- A view that measured an element is described again when that element is gone, and not only when it has another size.
- An image that moves is seen one whole frame after another, when `limits.glyphs.pictures_side` has room for two. On a
  busy computer, parts of two frames were seen at once.
- An app with more than 256 KB of new shapes in each frame, such as twelve charts that move, shows all of them. The last
  ones were missing all the time, and nothing said so. The memory for them grows until `upload_bytes_max`.
- A shape is seen also when what is in sight of it is more than 4,096 pixels away from the corner of its drawing.
- The shadow of something out of sight is painted where it is seen, also when what is beside it changes its size at the
  same time.
- A font that the app brings is not said to be missing when the computer does not have it.
- An absolute element without insets wraps what is inside before the edge of its parent, and no longer goes out.
- In X11, moving the wheel while something is dragged out of the app does not let it go there.
- In X11, what is dragged out of the app over a program that does not answer can be let go in the next one.
- In X11, fingers go on working after a window closes with one on it, or after one goes up while the mouse drags.
- In X11, a copy is not lost when another program copied something just before.
- An SVG may write the words of its styles with capital letters, as in `fill="None"`.
- The box of a check box, a switch and the mark of a choice keep their size beside a label that does not fit, and a long option of a `Select` ends in "…" before its arrow.
- A `TextField` or `TextArea` with nothing in it and no placeholder is as tall as with a letter, and so is a `Select` with nothing chosen. `Text.Marks.keeps_line` does the same for any text.
- In Linux, text is seen when the font of the person only has pictures in black and white, as Terminus in its `.otb`: the next font has its turn, and `list_font_families` leaves that one out.
- An SVG whose names have another prefix than `svg:`, as Python writes them, is read.
- An SVG with `transform-origin` in another place than the start, or with the size or the place of a shape in a style (`style="r:20px"`), is refused with `error.Unsupported`. It was drawn without them.
- In X11, a paste after one that was too slow gives what was copied, and not the late answer to the first one. The same for what is dropped.
- A finger goes on with what it began to scroll until it goes up. A list that came under the place where it had come down took the rest of the movement.
- A letter that begins a shortcut of two keys stays in the field where it was written when the next thing is a tap of a finger, or what a screen reader asks for.
- A small corner is painted as it is said when the others have a large number, such as 9,999. It was painted sharp.
- In X11, a wheel that turns while the pointer enters a window does not scroll the other way.
- An SVG whose colors are `var(--name, color)` or `hwb()` has those colors. One that gives a value to a name and asks for it is refused with `error.Unsupported`.
- A letter that is much wider than its size, as `﷽`, is painted while any part of it is inside of its field.
- A screen reader hears and finds what is in a popup that goes past the edge of its window.
- A screen reader hears a long text, and a row with one, to its end. It only had the first 1,024 bytes.
- On a Mac, the bold of a font of the computer that has all its weights in one file, as STIX Two Text, is bold.
- The `weight` of a font that comes with the app is heard when its file has several weights. It was always drawn as the file is without choosing.
- On Linux and Windows, a second window with more than some 2,000 different letters shows all of them.
- No `marks` that an app says of its text stop it: not with a press in it, and not with a screen reader on a Mac.
- A tooltip that the app hides or shows by itself, while the pointer waits over it, does not stop the app later.
- `scroll_to` with a place that is not a number, and `move_rows` from after the end of the text, do not stop the app.
- On a Mac, a key that is pressed after a flick ends its inertia, and no longer zooms or scrolls sideways with it.
- On a Mac, languages that few people write, as Dhivehi or Yi, and the letters of Hong Kong are no longer boxes.
- Words of Marathi such as the one for app no longer have a dotted circle in the middle.
- A dashed line with points that are far too large to be placed is not drawn, instead of stopping the app.
- Asking to see a row of a list whose rows are numbered near the last number that there is does not stop the app.
- On a Mac, command goes by the letters that the layout has with it, as in Dvorak - QWERTY ⌘ or in Devanagari.
- On a Mac, a rare Chinese letter that no font can draw no longer stops the app for some ms each time.
- Fading a color with a spring, a timer of no time and other numbers outside of their ends no longer stop the app.
- Shortcuts with shift are heard with the letters of Turkish, Romanian, Vietnamese and many languages of Africa.
- On a Mac, no letter is lost when an input method says more than one thing with the same key.
- On a Mac, a web page or another view of the system is sharp wherever its element is.
- A dashed line around a circle, an arc or a very round box has no lump where it starts or where its corners meet.
- An SVG whose styles were written by a browser, as in `fill: url(&quot;#g&quot;)`, has its gradients and clips.
- A box with an `aspect` that clips or scrolls keeps its shape in a row that is full, whatever is inside of it.
- The fill of a turned box stays within its border when the sides of the border are not equal, and so do its pattern
  and the shadows inside of it.
- The keys that go by words, or delete them, pass over quotes, dashes, `…`, `¿` and the signs of any other language, as
  they do with a comma. Orca reads them with the word before.
- A screen reader that asks for the letter at a point gets the one that is there also in its right half, and VoiceOver
  gets whole the ones with accents and the emoji made of several.
- Chinese and Japanese are seen on a Mac. Most of their letters were boxes, and each frame that brought new ones stopped
  the app for up to half a second. In every system a font that cannot be used is opened once, and not for each letter.
- On a Mac and in Wayland, the words that an input method offers are next to the caret also in a popup that the edge of
  the screen moved.
- A finger goes on with the page when the list that it came down on goes away before it moves.
- An element with an `aspect` grows when the text or the elements inside need more than its shape. They went out over what comes next.
- In Linux, a link, a file or a notice that the app asks for right before it closes arrives. It was lost, so a launcher that closes at once opened nothing.
- The guide closes the channel of a thread before it waits for it. In the order that it gave, an app whose thread had more to say than the app had read never ended.
- A screen reader says each `.alert` and each `.status` of a window when its text changes, up to 32. It only said the last one, so what was wrong with the first field of a form was not heard.
- On Windows and on a Mac, shortcuts with letters work with the layouts of Russian, Greek and others without Latin letters. On Linux, `ctrl+q` of Greek and `ctrl+w` of Hebrew do too.
- Bringing into sight a row that is seen already paints nothing, and leaves the wheel to the page around its list.
- What the desktop shows of something that is dragged over an app is of the window under it. A window that opened after another one closed took anything, anywhere, and lost it.
- A box with an `aspect` becomes narrower when its `min_width` is said and what is inside does not count any more, also when it is the number that `aspect` had worked out.
- An app may paint an image again with the same `Ui` after the GPU failed in the one before. It ended with an assertion.
- Who hears a drag, two fingers, a press of the trackpad or a key begin hears its end too when its element is gone by then, as when the wheel takes the row that is held out of its list. A drag and two fingers end with `cancel`.
- On Windows, an app may close a window while it changes to a screen with another scale, or while its menu is open. It ended with a memory fault.
- On Windows, what an app asks of a window that is minimized is as it says when the window comes back: its size, its screen, maximized or full screen. The end of a film does not bring the window back.
- In X11, on Windows and in full screen on a Mac, a size that the app asks for while its window is as large as the screen is kept for when it goes back.
- On a Mac, a window with `is_dialog` stays over the first one, and moves with it. It went behind as soon as that one was pressed.
- On Windows, `context.reduces_motion()`, `context.text_scale()`, `context.saves_power()` and `ui.hear_sleep` say what the system says. They never changed.
- A limit that an app gives and that cannot be used, such as 1,000 glyphs or an atlas of 8,192, ends the program at its start with its name, its value and what it takes, before a window opens. A view with more than 64 elements inside of each other and a grid with more than 16 columns say so too. They all ended with "assertion failed".
- In a `TextArea`, the caret is seen after spaces at the end of a full row. It went out of the box with them.
- In a `TextArea`, Home and End go to the ends of the row that is seen, and command with the arrows does so on a Mac. They went to the ends of the whole line, which may be rows away. `TextAction` has the ends of a row apart, with names such as `.row_start`, and `RowsAsked` has a `tag` that comes back in `Pointed`.
- A row that wraps is no narrower than its widest item when a negative margin of another one makes all of them take less.
- On Wayland, taps go on working after a window closes or hides with a finger on it, and after the desktop takes the finger to move a window or to drag something out. After one closes with a button of the mouse held, the next press can move a window at once.
- On Wayland, what floats and moves or grows from the moment that it opens, as a menu that slides in, is seen all the way. It was not seen until it stopped.
- On Wayland, a menu or a tooltip that is open goes along when its window gets shorter, or when the desktop has to move it to keep it on the screen.
- An element that leaves a row aligned by its letters does not make its new parent lay out all its children again for nothing.
- In X11 a finger moves a window by a title bar of the app, and pulls its edges to change its size. Only the mouse did.
- A row that stops aligning by its letters does not lay out all its children again when one of them is touched.
- In X11 a size that an app asks for right after `.maximize` or `.full_screen` is kept for when the window goes back. It was lost until the desktop had answered.
- What was let go in a window that closes before it arrives is not dropped in the next window that opens.
- In X11, when a program ends while something of it is dragged over the app, the place under it stops being lit.
- In X11, Escape gives up what is dragged out of the app, and the app does not hear the key.
- In X11 a window that is minimized is not drawn, also when something in it moves.
- A window that `Ui.Options.windows` does not count, a notice with too many buttons, and too many channels, global shortcuts or pixels of the tray end the app with the name of the limit and what it takes.
- An absolute element that moves, and a child of a column that is as wide as its text and gets wider, do not lay out all of their siblings again.
- A question about a secret while the app waits for the answer of another one hears `failed`. It heard nothing.
- A call to open links that is not whole opens none of them. They were opened with the next good one.
- On Wayland, a popup whose first image fails is not asked to move until it has been drawn.
- A caret that was seen is still seen after the window, or what scrolls around it, gets smaller.
- A text in a cell of a grid that gets wider does not lay out the other cells again, unless the columns or the rows change.
- When what has the focus goes away or turns itself off, Tab goes on from where it was. It started again from the first element.
- A view that says which row of its list is the first one is described again when that list is made again, and starts at its first row. It went on saying the row of the one that was gone.

## 0.9.0, 2026-12-27

**Fixed**

- With several windows, a view that asked who has the focus, how large something is, how far it is scrolled or
  which rows are seen was sometimes answered about another window.
- An empty list of options, a number that is none, and bytes that are not text in a control no longer end the
  app.
- A `Dialog` in a window lower than it scrolls, so its buttons are always within reach.
- `ImageApp` lets time go on, so what moves is painted at its end, and its PNG says which colors it has.
- A timer that also asks something of a window no longer freezes the app.
- A window with more shapes in its drawings than are remembered only works out again those that do not fit.
- On Linux an app that is opened again comes to the front also from a terminal, and in GNOME.
- X11: menus stay inside of the screen, the mouse goes on after something is dragged, and long texts are pasted
  whole.
- Windows: a minimized window rests, what moves goes as fast as the screen, F10 does not take the keyboard, and
  bold text is bold.
- What a portal, a keyring or an icon theme says wrong no longer ends or freezes the app.
- After a dialog that takes away what had the focus, the closest element that is left has it. A menu or a list
  that is open when a dialog comes is closed.
- `on_pinch` hears the end when the pointer leaves, a shortcut of two keys does not run the one of its second key,
  and a window that is put away is not read by a screen reader.
- With the colors of Display P3, the background of a window has the color that the app gives it.
- An app that is opened while its last process ends becomes the first one.
- X11: works without a window manager, reads the keyboard once when it changes, scrolls as in Wayland, and keeps the
  size of each window when the scale changes. A library that is missing is named in the log.
- Windows: the menu of the window opens with Alt and the space bar, and the app goes on while it is open. An emoji
  from another program is written, and an app that asks before closing keeps the session until it is answered.
- Packages for Linux say which files are of a kind of the app, `1.0.0-rc.1` goes before `1.0.0` in a `.deb`, and
  a `;` in the name of an app is only a `;`.
- A frame that does not fit, a window that closes or a pointer that leaves no longer loses the end of a press of the
  trackpad, nor tells the wrong element that the focus left it.
- An arrow or a click in a very long paragraph takes as long as in a short one, also with an accent after every
  letter.
- Copying while the cursor goes up or down keeps its column.
- A menu that is opened again from the one outside closes those that were open inside of it.
- A photo whose pieces are larger than `upload_bytes` is named in the log, and the app rests.
- SVG: a transform, a `viewBox`, points or a sheet that are not right are taken as browsers take them, instead of
  refusing the file. So are units in capitals, `initial` and a focus out of its circle. A color written with the
  number of a letter is refused, and not black.
- Where a curve meets another line, the corner is as sharp as the curve and not as its first piece.
- Two entities that destroy each other in `before_destroy` no longer end the app.
- What is cut, scrolled away or leaving is not found by a screen reader at a point, nor read as a part of a name.
- SVG: a line that is turned and then flattened has all of its corners.
- Writing at the end of a very long line, and pressing in a long text, take as long as in a short one.
- A window that changes its size at a bad moment in X11 or Windows, and one that hears its first size late, are
  drawn as the others.
- Wayland: menus move without closing with desktops that have version 3, 4 or 5 of the shell.
- Windows: icons of up to 512 pixels, and the screen stays on while any window wants it.
- On a Mac a tooltip lets the clicks through, and nothing waits after a menu was open.
- A click ends on the element where it started, and one press in each of two windows is not a double one.
- A slider gets to its end, a select or a menu that cannot be used any more closes, and escape closes any menu.
- Writing in a field that is longer than its box does not move the text, and the caret of a text with rows keeps
  the right column.
- What starts or stops scrolling is laid out again, also when nothing else of it changes.
- The inspector goes back in all of the windows of an app, and leaves none of them painted.
- Screen readers are told what is new in each window once, and nothing of what was written in secret.
- Windows: a dialog keeps its size, and the pointer that is dragged out of a window leaves it once.
- On a Mac, a shortcut with an arrow or an F key that the system has is said to be refused.
- Erasing a long text, loading thousands of images and going back in time take as long as with a few.
- In a line of any length, erasing at its end, moving by letters and dragging over it read only what is near.
- Doing again a mark around a text selects what it did the first time, a slider goes back from its end to the
  step before, and another text in an area starts another column.
- With its room full, the inspector keeps its moments while nothing changes.
- SVG: the first tag is moved and hidden as any other, a tone may be in turns, radians or gradians, a paint may
  fall back to `currentColor`, and what a style turns off is not a reason to refuse a file.
- PAM and PBM files with a blank or a comment in a rare place are read as other programs read them.
- A window that closes or is hidden with a button held, with the pointer or with the focus lets go of them, so the
  next one hears its first click. What waited about it is not of the next one.
- A window that nobody can see any more is not drawn for it.
- A popup that is modal, or has something modal inside, stays open. A menu or a list whose page goes away closes.
- A click ends on its button also when the button is made again before the next frame, a new field starts where its
  text does, and the first key of a shortcut that a click forgot does nothing while it is held.
- An app can be painted into an image after its window closes, and `ImageApp` follows the time for as many images
  as are asked.
- X11: another keyboard does not stop the wheel, the mouse and the keyboard go back to the window that is left,
  moving a window over a slow connection does not stop the app, and old programs can paste its texts.
- Windows: a window with a title bar of the app opens with its size, a hidden one stays hidden, and a dialog rests
  while its app is minimized. On a Mac a window that the app put away stays away.
- X11 and Windows: an app that starts without a window does not show an empty one for a moment.
- SVG: a clip hears `clip-rule` and `visibility` of the tags around it, and an arrow at one end stays when the other
  has none.
- Lossless WebP files with many groups of codes are read, as other programs write for many small pictures.
- In a long line, going by letters in Korean and by words in Russian, Arabic or Chinese reads only what is near, and
  the cursor does not stop inside of a letter after three rare signs of India.
- A packed app has the notices of Unicode, of the protocols of Wayland and of Vulkan too.
- `zig build` with a module that does not exist says so in each step that takes one.
- Going by words stops at no space, also those that do not break a line, and in a list with commas and no spaces it
  reads only what is near.
- `TextArea.surround` leaves the cursor at the end of the selection where it was.
- With the inspector, going on from an earlier moment never brings back what was discarded, and only looking at one
  loses nothing of what can be undone.

**Changed**

- A new size of a window takes less time and less CPU, most of all with a lot of text
  ([figures](docs/BENCHMARKS.md)).
- `FileKind.is_own` says that a kind of file is of the app, and only then a package for Linux names it for the whole
  desktop.
- A font family that the computer does not have is named once in the log, with the one that is used. On a Mac
  its `fallbacks` go before what the system would choose, as on the others.
- A packed app has the licenses of what is inside of it.
- `testing.Person` writes any text, however long. `clicks` presses the middle of what is seen of something, and gives
  `error.NotSeen` when it is cut, scrolled away or covered.
- `HeadlessApp` takes `glyphs`, the same limits of letters and pictures as `App`.
- Each error that is fixed says which check looks for others like it, and there are new ones: what things cost with
  eight times the content, models of the controls, and whole apps with hardly any room
  ([ADR 0146](docs/adr/0146-an-error-looks-for-its-family.md)).
- `zig build check` is what to run after each change of gpuzi, and whole apps are used at random
  ([ADR 0144](docs/adr/0144-the-checks-guard-the-code-and-not-the-plan.md)).

## 0.8.0, 2026-12-25

**New**

- Windows of any kind: without a frame, always in front, of a fixed size, or that let the pointer through.
- X11, when there is no Wayland. It is being tried.
- Windows, which is being tried and has only run in wine.
- Videos, views of the system on a Mac, and the picture of another screen or window.
- An app without a window: the tray and shortcuts that are heard in any program.
- Dialogs that have to be answered first, what closes while it leaves, springs and patterns.
- BMP, TIFF, ICO, CUR and the PBM family, and the colors of Display P3.
- Shortcuts that a person writes in a file.
- Packages: `.tar.gz`, `.deb`, AppImage, and an app for any Mac.
- `context.paint_window` makes a picture of an open window.

**Fixed**

- 107 issues. The ones that an app may notice are in [docs/migrating.md](docs/migrating.md).

## 0.7.0, 2026-12-24

- The errors of `App.init` and `App.run` have names of gpuzi, the same on every system.
- What is asked to have the focus is scrolled into view, and a tooltip lets the pointer through.
- What the shaping of a text answered is kept for when it comes back.
- 27 errors fixed.

## 0.6.0, 2026-12-24

- VoiceOver, services and the menus of a Mac.
- Fields for passwords, shadows inside, windows that let what is behind be seen, and letters with stripes.
- More of the lines of CSS, more styles for lines, keys pressed in order, and gestures with fingers.
- News of the computer: that it sleeps, its power and its network.

## 0.5.0, 2026-12-24

- A view knows its window and its place, and any element can be brought into view.
- A window can ask before it closes, and can keep the screen awake.
- Menus, tooltips and selects go on being drawn after their first four images. An app with 0.4.0 should move.

## 0.4.0, 2026-12-24

- Windows and channels have a type of their own, so that one is never taken for the other.
- The memory of a window is what it uses, and what did not change is taken from the frame before.
- Large images have smaller copies, and edges fall on whole pixels.
- macOS is in the same code. It is being tried.

## 0.3.0, 2026-12-23

- The graphics card opens while the first view is drawn, so an app starts sooner.

## 0.2.0, 2026-12-22

- What only one system has is in a place of its own, such as `gpuzi.linux`.
- A list opens where it was left, and texts that are only read can be selected.

## 0.1.0, 2026-12-22

The first version whose interface is written down and compared in every change: layout, text, controls, lists,
images, animation, several windows, the desktop, screen readers, and the tools.
