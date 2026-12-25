# Things that move

The program of this page is [motion.zig](../../examples/guide/motion.zig).

What moves is described again for each frame of the screen, with the time that `context.now_ns()` says. The view
asks for it with `context.next_frame()`, for as long as something moves. When nobody asks, the window sleeps.

A person may have asked their system for less motion: `context.reduces_motion()` says so. Then go to the end at
once, with a duration of 0.

## From one value to another

`Transition` takes a number, a point or a color to another one in a time that you say. `Spring` does it as a
spring: it may go over its place and come back, and when it is sent somewhere else halfway it keeps the speed
that it had. Use a spring for what a person moves or changes many times, and a transition for a color or
something that fades.

Keep it in the state of the view, start it in a handler, and read it in `describe`:

<!-- from examples/guide/motion.zig -->
```zig
pub fn toggle(page: *Page, context: *Context) void {
    const state = &page.state;
    const now = context.now_ns();
    state.is_open = !state.is_open;
    state.is_working = state.is_open;
    // It may still be moving: it goes on from where it is, and as fast as it was going.
    const feel: gpuzi.SpringFeel = .{ .duration_ns = 300 * std.time.ns_per_ms };
    state.width.go(if (state.is_open) 240 else 40, now, feel);
    state.turn.go(if (state.is_open) std.math.pi else 0, now, .{ .bounce = 0.4 });
    context.notify();
}
```

`duration_ns` is about how long it takes to get there. `bounce` goes from 0, which never goes over its place, to
`SpringFeel.bounce_max`. A number may go over its place on both sides, so a width needs a `@max`.

## An image that turns, grows or jumps

A change of a width or a margin lays out the window again, and moves what is beside it. A `pose` only changes
how an image is drawn: its box, its clicks and what is around it stay where they are.

<!-- from examples/guide/motion.zig -->
```zig
try builder.leaf(.{
    .style = .{
        .width = .{ .points = 24 },
        .height = .{ .points = 24 },
        .margin = .all(8),
        .shrink = 0,
    },
    .image = state.star,
    .tint = theme.accent,
    // Only the image turns. Its box stays, and so does all that is around it.
    .paint = &.{ .pose = .{ .turn = state.turn.value(now) } },
});
```

`scale` makes it larger or smaller around its center, and `x` and `y` move it. The image keeps the pixels of its
box, so one that stays large is sharper with a larger box. What `clips` around it still cuts it.

## Stripes and squares

`Pattern` paints stripes or the squares of a board over the fill of a box, within its border. The stripes move
with `shift`:

<!-- from examples/guide/motion.zig -->
```zig
/// Its stripes go to the right for as long as it works.
fn add_bar(builder: *gpuzi.Builder, now_ns: u64, is_working: bool) !void {
    const period_ns = 500 * std.time.ns_per_ms;
    const part = @as(f32, @floatFromInt(now_ns % period_ns)) / period_ns;
    try builder.leaf(.{
        .style = .{ .width = .{ .points = 240 }, .height = .{ .points = 12 } },
        .fill = theme.accent,
        .radius = 6,
        .paint = &.{ .pattern = .{ .stripes = .{
            .color = .{ .red = 255, .green = 255, .blue = 255, .alpha = 60 },
            .width = 8,
            .gap = 8,
            .shift = if (is_working) part * 16 else 0,
        } } },
    });
}
```

They look as if they never ended when `shift` goes from 0 to `width` and `gap` together, and starts again.

## What goes away

What a view does not describe any more is gone in the next frame. For a row that closes, a notice that fades or a
panel that slides away, the app describes it a moment longer. The program is
[leaving.zig](../../examples/guide/leaving.zig), and it does four things:

1. **It keeps what is leaving**, and marks it with `is_leaving`. From that moment on neither the element nor what
   is inside it takes a click, a key or the focus, and a screen reader does not find it. What is behind it does.

<!-- from examples/guide/leaving.zig -->
```zig
try builder.open(.{
    // Of the file and not of its place, so each row keeps its own when another one closes.
    .key = 1 + index,
    .style = .{
        .direction = .row,
        .gap = 16,
        .height = .{ .points = file.height.value(now_ns) },
        .shrink = 0,
    },
    .clips = true,
    // From here on it is only a picture: no clicks, no focus and no screen reader.
    .keys = &.{ .is_leaving = file.where == .leaving },
});
```

2. **It moves it.** Its height closes the room that it had, and `opacity` fades it in its place. With
   `reduces_motion` the time is 0.

<!-- from examples/guide/leaving.zig -->
```zig
pub fn delete(page: *Page, context: *Context, index: u32) void {
    const state = &page.state;
    const now = context.now_ns();
    state.files[index].where = .leaving;
    state.files[index].height.go(0, now, page.time_to_leave(context));
    state.deleted = index;
    state.is_told = true;
    state.opacity.go(1, now, page.time_to_leave(context));
    page.finish(context);
}
```

3. **It takes it out** when the movement ended, with a timer:

<!-- from examples/guide/leaving.zig -->
```zig
/// Takes out what is done leaving, and comes back for the rest.
pub fn finish(page: *Page, context: *Context) void {
    const state = &page.state;
    const now = context.now_ns();
    var is_waiting = false;
    for (&state.files) |*file| {
        if (file.where != .leaving) continue;
        if (file.height.is_moving(now)) is_waiting = true else file.where = .gone;
    }
    if (!state.is_told and state.deleted != null) {
        if (state.opacity.is_moving(now)) is_waiting = true else state.deleted = null;
    }
    context.notify();
    if (!is_waiting) return;
    // Without room for a timer they stay closed and transparent until the next change.
    _ = context.timers().after(context.on(.finish), leaving_ns) catch {};
}
```

4. **If it comes back halfway**, it goes on from where it is:

<!-- from examples/guide/leaving.zig -->
```zig
/// It may be halfway: it comes back from where it is.
pub fn undo(page: *Page, context: *Context) void {
    const state = &page.state;
    const now = context.now_ns();
    const file = &state.files[state.deleted orelse return];
    file.where = .here;
    file.height.go(row_height, now, page.time_to_leave(context));
    state.is_told = false;
    state.opacity.go(0, now, page.time_to_leave(context));
    page.finish(context);
}
```

An entity that such an element shows has to live until step 3, so destroy it there. A dialog that leaves is not
modal any more, and the focus goes back at once.

## Less often, when nobody would notice

What moves is drawn as often as the screen shows a frame. An app that moves all day, such as a chart or a bar,
can spend less with `pace` in the options of `App`:

<!-- from examples/guide/motion.zig -->
```zig
try app.init(init.gpa, .{
    .title = "Motion",
    .app_id = "org.example.motion",
    // 30 times in a second is enough while the person is somewhere else.
    .pace = .{ .inactive_ns = gpuzi.Pace.calm.inactive_ns },
}, ui.view());
```

`inactive_ns` is the least time between two frames of a window without the focus, `saving_ns` while the computer
saves energy, and `hot_ns` while it is too hot. The last two need `.hears_power = true` in the options of the
desktop ([outside.md](outside.md)), and `.pace = .calm` has all three.

What a person does in a window is always shown at once, and so is a new size. What a timer or a message changes
waits for the pace. A panel of the desktop never has the focus, so `inactive_ns` always counts for it.
