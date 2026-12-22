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

## Rows of any height

<!-- from examples/guide/lists.zig -->
```zig
pub fn describe(
    messages: *const Messages,
    _: *const Context,
    builder: *gpuzi.Builder,
) !void {
    var style = fills;
    style.padding = .all(8);
    const rows = try builder.open_measured_rows(.{
        .key = 1,
        .style = style,
        .scroll = &.{ .thumb = theme.border },
    }, .{
        .count = messages.state.count,
        // The lowest one: a line and its padding.
        .least_height = 36,
        // A chat starts at its end, and stays there while messages arrive.
        .stays = .at_its_end,
    });
    for (rows.first..rows.end) |row| {
        var room: [256]u8 = undefined;
        const text = message(&room, @intCast(row));
        // A margin is not a part of the row, so the space around the bubble is padding.
        try builder.open(.{ .key = 2 + row, .style = .{ .padding = .all(4) } });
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
the user scrolls up. If you add rows before the first one, take as many from `numbered_from`, and what is seen
does not move.

The space between two rows is part of a row. Use padding for it, and not a margin or a gap.

## Something that scrolls and is no list

Any element with a `key` and a `scroll` scrolls when its content is larger. What is inside does not shrink. Use
it for a page of text or a long form. For many rows use a list: here everything is described.
