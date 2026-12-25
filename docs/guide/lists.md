# Lists

The program of this page is [lists.zig](../../examples/guide/lists.zig). It has a list of 100,000 files and a
chat.

A list describes only the rows that can be seen, and a few more. So it takes the same work with a hundred
rows as with a hundred thousand.

## The size of the list

A list scrolls, so its height must not come from what is inside. Give it this style, or a height in points:

<!-- from examples/guide/lists.zig -->
```zig
/// As tall as what is left where it is, and not as what is inside. A list needs it.
const fills: gpuzi.Style = .{
    .grow = 1,
    .basis = .{ .points = 0 },
    .min_height = .{ .points = 0 },
};
```

**If you forget it, the list is as tall as its rows, so nothing scrolls.** With more rows than fit in the
window, a debug build stops and says which view has that list. Other builds write a warning and show only the
first rows.

This is also true for the boxes around the list, up to one with a height of its own.

## Rows of one height

<!-- from examples/guide/lists.zig -->
```zig
pub fn describe(files: *const Files, context: *const Context, builder: *gpuzi.Builder) !void {
    const rows = try builder.open_rows(.{
        .key = list_key,
        .style = fills,
        .scroll = &.{ .thumb = theme.border },
    }, .{ .count = count, .row_height = row_height });
    try builder.say(.{ .role = .list, .name = "Files" });
    for (rows.first..rows.end) |index| {
        const row: u32 = @intCast(index);
        var room: [32]u8 = undefined;
        const name = std.fmt.bufPrint(&room, "file {d}", .{row}) catch unreachable;
        try builder.leaf(.{
            // Zero is no key, and one is the list.
            .key = 2 + index,
            .style = .{ .height = .{ .points = row_height }, .padding = .all(4) },
            .fill = if (row == files.state.chosen) theme.border else .transparent,
            .hovered_fill = theme.hovered,
            .on_click = context.on_with(.choose, row),
            .text = .{ .bytes = name, .style = theme.text },
        });
        try builder.say(.{ .role = .list_item, .row = .{ .index = row, .count = count } });
    }
    builder.close();
}
```

- The list needs a `key` and a `scroll`. `thumb` is the color of the mark that shows how far it is scrolled.
  It is transparent by default.
- `open_rows` returns which rows to describe. Describe all of them and nothing else.
- Each row has a key that depends on its number. The one of the list may not be used again.
- Every row must be as tall as you said.
- `say` tells a screen reader what this is. For a list that is important, because it only finds the rows that
  are described.

To show a row that may be far away:

<!-- from examples/guide/lists.zig -->
```zig
pub fn show_last(_: *Files, context: *Context) void {
    context.reveal_row(list_key, count - 1);
}
```

Up to eight lists can be asked in the same function. The last row asked of a list is the one that counts.
If that function also changes the rows, the number is the one that the row has in the new list.

## Rows of any height

<!-- from examples/guide/lists.zig -->
```zig
pub fn describe(
    messages: *const Messages,
    _: *const Context,
    builder: *gpuzi.Builder,
) !void {
    const state = &messages.state;
    var style = fills;
    style.padding = .all(8);
    const rows = try builder.open_measured_rows(.{
        .key = 1 + state.chosen,
        .style = style,
        .scroll = &.{ .thumb = theme.border },
    }, .{
        .count = state.counts[state.chosen],
        // The lowest one: a line and its padding.
        .least_height = 36,
        // A chat starts at its end, and stays there while messages arrive.
        .stays = .at_its_end,
        // And after another chat it is where it was left.
        .opens_at = state.places[state.chosen],
    });
    for (rows.first..rows.end) |row| {
        var room: [256]u8 = undefined;
        const text = message(&room, @intCast(row));
        // A margin is not a part of the row, so the space around the bubble is padding.
        try builder.open(.{ .key = 3 + row, .style = .{ .padding = .all(4) } });
        try builder.leaf(.{
            .style = .{ .padding = theme.padding },
            .fill = theme.surface,
            .radius = theme.radius,
            .text = .{ .bytes = text, .style = theme.text },
        });
        builder.close();
    }
    builder.close();
}
```

`least_height` is the height of the lowest row that you expect. A lower row is made as tall as that. The
closer it is to the truth, the fewer rows are described for nothing.

`.stays = .at_its_end` is for a chat: it starts at the last row and stays there while others arrive, unless
the user scrolls up. `reverse` in the style is not for that, and a list with it stops the app. If you add rows
before the first one, take as many from `numbered_from`, and what is seen does not move.

The space between two rows is part of a row. Use padding for it, and not a margin or a gap.

A list that is no longer described forgets where it was. To open it there again, as when somebody goes from
one chat to another and comes back, ask before you change what is shown, and give the answer back:

<!-- from examples/guide/lists.zig -->
```zig
pub fn change_chat(messages: *Messages, context: *Context) void {
    const state = &messages.state;
    // Null when that list has no rows or was never shown.
    state.places[state.chosen] = context.row_place(1 + state.chosen);
    state.chosen = 1 - state.chosen;
    context.notify();
}
```

Each chat has its own key here, so each one is another list.

`opens_at` counts only until the list is shown with rows, so you do not have to take it away, and the rows may
arrive after the list. The answer also says `is_at_end`, for a button that goes to the last message. A list that stays at its end and was left there opens
at its end, with what came since.

## Something that scrolls and is no list

Any element with a `key` and a `scroll` scrolls when its content is larger. What is inside does not shrink. Use
it for a page of text or a long form. For many rows use a list: here everything is described.

`context.scroll_of(key)` says how far it is, across and down, and `context.scroll_to(key, offset)` moves it
there. With them a canvas follows the pointer that drags it, or keeps its center when it gets larger. They also
work in a list with rows of one height.

`context.reveal(key)` brings an element to where it can be seen, whatever scrolls around it. Use it for what opens
below the edge, such as a form at the end of a side bar. The element may be shown for the first time in the same
turn. What the user reaches with Tab is brought by itself.
