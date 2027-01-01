# Boxes and texts

The programs of this page are [boxes.zig](../../examples/guide/boxes.zig) and
[texts.zig](../../examples/guide/texts.zig).

## Where a box goes

`Element.style` has the rules of flexbox, with the names of CSS and `_` in place of `-`. If you know them,
these are the differences:

- `direction` is `.column` by default, and not a row.
- A size includes the padding. The border takes no room: it is painted over the edge, so give the box some
  padding.
- `min_width` and `min_height` are `.auto`: a box does not get smaller than what is in it. A box that scrolls,
  or that has to be smaller than its content, needs a minimum of zero.
- There is no `z-index`, and no layout from right to left. What is described later is painted over what came
  before.

A length is `.auto`, `.{ .points = 20 }` or `.{ .percent = 50 }`. Points are units of the desktop: with a
scale of 1.5, each one is 1.5 pixels.

This is a bar at the side, as tall as the window, with something at its bottom:

<!-- from examples/guide/boxes.zig -->
```zig
fn add_sidebar(page: *const Page, context: *const Context, builder: *gpuzi.Builder) !void {
    try builder.open(.{
        .style = .{ .width = .{ .points = 180 }, .shrink = 0, .padding = .all(8), .gap = 4 },
        .fill = theme.surface,
    });
    for ([_][]const u8{ "Inbox", "Sent", "Archive" }, 0..) |name, index| {
        try builder.leaf(.{
            .key = 1 + index,
            .style = .{ .padding = theme.padding },
            .fill = if (index == page.state.chosen) theme.border else .transparent,
            .hovered_fill = theme.hovered,
            .paint = &.{ .hovered_color = theme.accent },
            .pointer = .pointer,
            .radius = theme.radius,
            .on_click = context.on_with(.choose, @intCast(index)),
            .text = .{ .bytes = name, .style = theme.text },
        });
    }
    // Takes what is left, so the last one is at the bottom.
    try builder.leaf(.{ .style = .{ .grow = 1 } });
    try builder.leaf(.{ .text = .{ .bytes = "3 folders", .style = theme.text } });
    builder.close();
}
```

- `width` with `shrink = 0` keeps the width, also in a narrow window.
- An empty box with `grow = 1` takes the space that is left, and pushes the last text to the bottom.
- `fill` is the color. `hovered_fill` is the color while the pointer is over the box.
- `paint` holds what few elements need. Its `hovered_color` is the color of the text and the icon while the
  pointer is over the box, also of those inside it. A photo without a `tint` keeps its colors, and so does what
  says `keeps_color` in its own `paint`, such as an arrow that stays quiet at the end of a row. `pressed_fill`
  is the color while the button of the mouse is held on it, and `hovered_border` that of its border under the
  pointer. `fit` says what an image does in a box of another shape. With `is_group` in a row and
  `follows_group` in the icon inside it, the icon looks as if the pointer were over it while it is anywhere over
  the row. `is_dashed` makes the border of dashes.
- `key` is the name of the element in its view. An element needs one when something is asked of it later: the
  focus, scrolling, its size, or the keyboard. Zero means that it has none. Give each row or button its own:
  in the whole view, and not only among the ones next to it, an element with `keys` or a `scroll` is the only
  one with its key. If not, tab and the pointer may find the other one, and a debug build says so in the log.

The first view of a window takes all of it.

## Sharing the space

<!-- from examples/guide/boxes.zig -->
```zig
/// Three that share the width, and go on in another line when they would be too narrow.
fn add_cards(builder: *gpuzi.Builder) !void {
    try builder.open(.{ .style = .{ .direction = .row, .wrap = true, .gap = 12 } });
    for ([_][]const u8{ "Today", "This week", "Later" }, 0..) |name, index| {
        try builder.open(.{
            .style = .{
                .grow = 1,
                .basis = .{ .points = 140 },
                .height = .{ .points = 90 },
                .padding = .all(12),
            },
            .fill = theme.surface,
            .paint = &.{ .gradient = .{ .to = theme.hovered } },
            .radius = 10,
            .border_width = 1,
            .border_color = theme.border,
            .shadow = .{ .y = 2, .blur = 8, .color = .{ .red = 0, .green = 0, .blue = 0 } },
        });
        try builder.leaf(.{ .text = .{ .bytes = name, .style = theme.text } });
        if (index == 0) try add_badge(builder);
        builder.close();
    }
    builder.close();
}
```

With `grow = 1` and the same `basis`, the three get the same width. With `wrap`, those that do not fit in a
line go on in the next one.

Other things that a line can do, all of them in `style`:

- `reverse` puts the items from the end: the first one is at the right, or at the bottom. `wrap_reverse` puts
  each new line above the one before it. The keyboard and a screen reader go on in the order in which you
  describe them, so do not use it to change what comes first.
- `row_gap` is the gap from one line to the next, when it is not the same as `gap`.
- `align_items = .baseline` puts the letters of a row at one height, although their sizes are not the same: a
  large number and its unit, or a label and what is written in its field. A box without letters stands on its
  bottom.
- `aspect` is the width divided by the height, such as `16.0 / 9.0`. Give the box a width of any kind and its
  height follows, or a height in points and its width does. What stretches does not follow: in a row, say
  another `align_self`. A text or other boxes inside make it larger when they need more. With
  `min_height = .{ .points = 0 }`, or `min_width` when the width follows, it keeps its shape and they go out of
  it. An image keeps the shape always, and so does what clips or scrolls.

`paint` has what few boxes need: a gradient, corners that are not all equal, and borders on some sides only.
It is a pointer to a value that may be temporary, because it is copied.

## A grid

<!-- from examples/guide/boxes.zig -->
```zig
fn add_keypad(builder: *gpuzi.Builder) !void {
    try builder.open_grid(
        .{ .style = .{ .width = .{ .points = 200 }, .gap = 6 } },
        .{ .columns = &.{ .{ .share = 1 }, .{ .share = 1 }, .{ .share = 1 } } },
    );
    var style = theme.text;
    style.alignment = .center;
    for ("123456789", 0..) |_, index| {
        try builder.leaf(.{
            .style = .{ .padding = .all(8) },
            .fill = theme.surface,
            .radius = theme.radius,
            .text = .{ .bytes = "123456789"[index..][0..1], .style = style },
        });
    }
    builder.close();
}
```

Each column is `.auto`, `.{ .points = 80 }` or `.{ .share = 1 }`, which is `1fr` in CSS. There may be 16
columns at most. Rows come by themselves. `style.column` and `style.row` say where something goes and how many
it takes.

## Over the rest

<!-- from examples/guide/boxes.zig -->
```zig
/// In a corner of what it is in, over the rest and without moving it.
fn add_badge(builder: *gpuzi.Builder) !void {
    try builder.leaf(.{
        .style = .{
            .position = .absolute,
            .inset = .{ .top = .{ .points = 8 }, .right = .{ .points = 8 } },
            .width = .{ .points = 10 },
            .height = .{ .points = 10 },
        },
        .fill = theme.accent,
        .radius = 5,
    });
}
```

An element with `.position = .absolute` takes no room among the others. `inset` is its distance to the edges
of the element that it is in. What has to go out of the window, such as a menu, is in
[controls.md](controls.md).

## Shadows

`shadow` of an element is one shadow under it. `shadows` in `paint` are up to three more, each with its own
spread, and any of them may be on the inside. This is from [glass.zig](../../examples/guide/glass.zig):

<!-- from examples/guide/glass.zig -->
```zig
/// A shadow close to it, one far away, and a line of light on the inside of its edge.
fn add_card(builder: *gpuzi.Builder) !void {
    try builder.leaf(.{
        .style = .{ .grow = 1, .padding = .all(16) },
        .fill = theme.surface,
        .radius = 14,
        .paint = &.{ .shadows = gpuzi.BoxShadow.several(&.{
            .{ .y = 1, .blur = 3, .color = black.faded(0.5) },
            .{ .y = 12, .blur = 24, .spread = -4, .color = black.faded(0.4) },
            .{ .y = 1, .color = white.faded(0.15), .is_inside = true },
        }) },
        .text = .{ .bytes = "Over the desktop", .style = theme.text },
    });
}
```

The ones inside are painted over the fill and under the border and the text.

## Texts

An element with `.text` is a text. `Text.Style` has its size, color, alignment and the height of its lines.
The color is black by default, which cannot be seen over the dark background of a new window.

A family is a number: its place in the list that you give at the start. Bold and italic are families of their
own:

<!-- from examples/guide/texts.zig -->
```zig
const options: gpuzi.Ui.Options = .{
    .entities = &.{.of(Page, 1)},
    .fonts = .{ .families = &.{
        .{ .name = "sans-serif" },
        .{ .name = "sans-serif", .weight = 700 },
        .{ .name = "monospace" },
    } },
};
```

`.name` is what Fontconfig finds. With `.bytes`, the family is a font file that your program brings, for
example with `@embedFile`. Letters that the family does not have come from other fonts of the system: first
from the names in `.fallbacks`, if you give some.

The person may not have the family that you name. Then the first of its `.fallbacks` that is there takes its
place, or else what the system finds closest, and the log says which one. An app whose columns need letters that
are all as wide says so: `.{ .name = "JetBrains Mono", .fallbacks = &.{"monospace"} }`.

`.features` turns on what a font has to offer, such as
`.{ .tag = "tnum".* }` for figures that are all as wide.

`gpuzi.list_font_families(arena)` gives the names of all the families of the computer, for a page of settings.
What the person chooses there counts from the next start.

Part of a text may look different. It may have another family, size or color, be underlined, or be a link:

<!-- from examples/guide/texts.zig -->
```zig
/// The places are in bytes, so they are written next to the words that they are about.
fn add_paragraph(builder: *gpuzi.Builder, on_click: gpuzi.Handler) !void {
    const words = [_][]const u8{ "This version is ", "much faster", ". See ", "the list", "." };
    const bytes = words[0] ++ words[1] ++ words[2] ++ words[3] ++ words[4];
    const bold_start = words[0].len;
    const link_start = bold_start + words[1].len + words[2].len;
    try builder.leaf(.{ .text = .{ .bytes = bytes, .style = theme.text, .parts = &.{
        .{
            .start = bold_start,
            .end = bold_start + words[1].len,
            .family = @backingInt(Family.bold),
        },
        .{
            .start = link_start,
            .end = link_start + words[3].len,
            .color = theme.accent,
            .is_underlined = true,
            .on_click = on_click,
        },
    } } });
}
```

`start` and `end` are in bytes. They must be where a character starts, in order, and never one inside of
another.

A text goes on in the next line when it does not fit. With `wraps = false` it stays in one line, and with
`has_ellipsis` that line ends in "…":

<!-- from examples/guide/texts.zig -->
```zig
/// One line, which ends in "…" when it does not fit.
fn add_file_name(builder: *gpuzi.Builder) !void {
    var style = theme.text;
    style.family = @backingInt(Family.mono);
    style.wraps = false;
    style.has_ellipsis = true;
    try builder.leaf(.{
        .style = .{ .width = .{ .points = 160 } },
        .text = .{ .bytes = "a-file-with-a-long-name.tar.gz", .style = style },
    });
}
```

With `marks = &.{ .cuts_start = true }` the "…" goes at the start instead, as with a path, where the last
name says the most. `cuts_middle` keeps both ends, as with a long name and its extension.

`letter_spacing` is the space after each letter, in points. A large title is often closer with a little less than
zero, as `-0.02 * style.size`. Letters that become one shape, as `fi` in some fonts, stay apart with it, and the ones
of a script whose letters are joined, as Arabic, do not change.

A part also says how its lines look, and how pale it is:

<!-- from examples/guide/texts.zig -->
```zig
/// What somebody wrote, with a wave under the word that is wrong and the note after it paler.
fn add_spelling(builder: *gpuzi.Builder) !void {
    const words = [_][]const u8{ "It ", "recieves", " a file", "  suggested by you" };
    const wrong_start = words[0].len;
    const note_start = wrong_start + words[1].len + words[2].len;
    try builder.leaf(.{ .text = .{
        .bytes = words[0] ++ words[1] ++ words[2] ++ words[3],
        .style = theme.text,
        .parts = &.{
            .{
                .start = wrong_start,
                .end = wrong_start + words[1].len,
                .is_underlined = true,
                .under = .{ .color = theme.accent, .is_wavy = true },
            },
            .{ .start = note_start, .end = note_start + words[3].len, .opacity = 0.5 },
        },
    } });
}
```

### Sharper letters

The edges of letters are made soft with grays, which is right on every screen. `App.Options.smoothing =
.stripes` uses the red, the green and the blue stripe of each pixel, so small letters are sharper on a screen
with few pixels. On one that is turned, or whose stripes stand in another order, they get colored edges. So let
the person choose, or leave it as it is. A Mac and a window that is not solid have grays anyway.

## Texts that are selected

A text is not selected unless you say so. [selecting.zig](../../examples/guide/selecting.zig) has a
conversation that is. `on_point` hears the press and the drag over a text, with a tag of yours that says which
one it is. A `gpuzi.TextSelection` in your state turns that into what is selected:

<!-- from examples/guide/selecting.zig -->
```zig
/// One for all of the messages: only one of them has something selected.
state: struct { selection: gpuzi.TextSelection = .{} } = .{},

pub fn point(conversation: *Conversation, context: *Context, pointed: gpuzi.Pointed) void {
    conversation.state.selection.point(pointed, messages[pointed.tag]);
    context.notify();
}

pub fn act(conversation: *Conversation, context: *Context, _: gpuzi.TextAction) void {
    const selection = &conversation.state.selection;
    // An empty text changes nothing.
    context.copy(selection.selected(selection.tag, messages[selection.tag]));
}
```

Each text shows its part of it:

<!-- from examples/guide/selecting.zig -->
```zig
for (messages, 0..) |message, index| {
    const tag: u28 = @intCast(index);
    const marks = selection.marks(tag, message, selected_color);
    try builder.leaf(.{
        .key = 2 + index,
        .pointer = .text,
        .keys = &.{ .on_point = context.on_point(.point, tag) },
        .text = .{ .bytes = message, .style = theme.text, .marks = &marks },
    });
}
```

- A double press selects a word, a triple one all of the text, and shift goes on from where it started.
- What is selected stays inside of one text.
- The tag has to name the same text later. When messages can come before the others, an index does not: use
  something of the message itself. Keep its bytes too, because it may be copied after it was scrolled away.
- `ctrl+c` goes to what has the focus. Here it is the box around the messages, with `takes_focus` and
  `.answers = context.answers(gpuzi.TextAction, &.{.copy}, .act)`.
- Each text with `on_point` takes one of `limits.keys`.

## Numbers that make no sense

A size that is negative or not a number is not drawn: the frame is refused, as when a limit is not enough.
See [limits.md](limits.md).

## What is not here

`Builder.open_drawing` draws lines and curves of your own. [chat_view.zig](../../examples/chat_view.zig) makes
a chart with it. For thousands of plain boxes, such as a heat map, `Pen.box` costs much less than an element or an
outline for each one. They take six `drawing_words` each, and nobody can point at one of them. `shadow`, `opacity`, `turn` and `clips` are fields of `Element`, with a comment for each one
in [element.zig](../../src/core/element.zig). With `shadow_spread`, in
`paint`, a shadow without blur is a ring around its box.
