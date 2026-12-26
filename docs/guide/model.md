# The model

The program of this page is [model.zig](../../examples/guide/model.zig): two counters, and a page that shows
their sum.

## Entities

An entity is a struct of yours that lives in the `Ui`. You never keep a pointer to it. You keep
an `Entity(T)`, which is a small value that says which one it is. If the entity is destroyed, `read` and
`lease` give null for it.

It has these fields and no others:

- `state`: what the entity knows. It may not have pointers or slices anywhere inside. It may have an
  `Entity(T)` or a `Handler`.
- `data`: optional. Pointers, slices and memory of its own go here. A type with `data` must have a public
  `deinit(*T)`, even when there is nothing to free. `deinit` gets no allocator: keep it in `data`.
  While you develop, the inspector keeps the past, and `deinit` may run long after the entity was destroyed.
  So nothing outside of the entity may point into it: what a thread writes in goes in memory of its own.

<!-- from examples/guide/model.zig -->
```zig
const Counter = struct {
    const Context = gpuzi.Context(Counter);
    const Step = enum { less, more };

    state: struct {
        count: u32 = 0,
        /// Who wants to know that it changed.
        on_change: ?gpuzi.Handler = null,
    } = .{},
```

Every type of entity goes in the list of `Ui.Options.entities`, with how many may live at the same time:

<!-- from examples/guide/model.zig -->
```zig
const options: gpuzi.Ui.Options = .{ .entities = &.{ .of(Page, 1), .of(Counter, 2) } };
```

## Views

A view is an entity with a function `describe`. It says what the view looks like now, from its state:

<!-- from examples/guide/model.zig -->
```zig
pub fn describe(
    counter: *const Counter,
    context: *const Context,
    builder: *gpuzi.Builder,
) !void {
    try builder.open(.{
        .style = .{ .direction = .row, .align_items = .center, .gap = 12 },
    });
    try add_button(builder, 1, "Less", context.on_with(.move, .less));
    var room: [16]u8 = undefined;
    const text = std.fmt.bufPrint(&room, "{d}", .{counter.state.count}) catch unreachable;
    try builder.leaf(.{ .text = .{ .bytes = text, .style = theme.text } });
    try add_button(builder, 2, "More", context.on_with(.move, .more));
    builder.close();
}
```

`open` starts an element, and what comes until `close` is inside of it. `leaf` is an element with nothing
inside. A view describes exactly one element, with the others in it.

`describe` gets a constant pointer: it cannot change the entity. It may call `builder` with `try`, and that
is the only error that it may return. For anything else, such as `bufPrint`, say what to do in place.

Texts are copied, so `room` may be in the stack.

## Handlers

A handler is a public function of an entity. You name it, and gpuzi calls it:

<!-- from examples/guide/model.zig -->
```zig
pub fn move(counter: *Counter, context: *Context, step: Step) void {
    switch (step) {
        .less => counter.state.count -|= 1,
        .more => counter.state.count += 1,
    }
    context.notify();
    if (counter.state.on_change) |handler| context.tell(handler);
}
```

`context.on(.clear)` is the handler for `clear`. `context.on_with(.move, .more)` also carries an argument: an
integer of up to 64 bits, a float, a bool, an enum, a packed struct or an `Entity`.

A handler that belongs to another entity is `entity.on(.name)`. To call one, use `context.tell(handler)`. It
runs after the function that is running now has finished. Only a handler can tell something. It may tell every
entity of the app, but handlers that tell each other in a circle stop the program.

## When a view is described again

`context.notify()` says that the view has to be described again. **Nothing else does it for you.** If you
change the state and forget `notify`, the window does not change.

Only that view is described again. Those around it and those inside of it are not. gpuzi then compares the
new description with the tree that it has, and does only the work for what changed.

A view is also described again by itself when:

- it asked for it with `context.next_frame()` while it was described, for something that moves;
- the focus, or the rows that are seen of a list, changed in it;
- it reads `context.window_state()`, `context.color_scheme()`, `context.reduces_motion()` or
  `context.focus()`, and that changed;
- it reads `context.row_place(key)`, and another row is the first one, or the end of the list came or went.

It is not described again when:

- the pointer comes over an element with `hovered_fill`. The color is painted without asking you;
- another entity that it reads has changed. This is the usual surprise, and the next section is about it.

## One view inside of another

An element with `.view` is the place of another view:

<!-- from examples/guide/model.zig -->
```zig
pub fn describe(page: *const Page, context: *const Context, builder: *gpuzi.Builder) !void {
    const apples = context.read(page.state.apples).?.state.count;
    const pears = context.read(page.state.pears).?.state.count;
    try builder.open(.{ .style = .{ .padding = .all(24), .gap = 16, .align_items = .start } });
    try builder.leaf(.{ .view = page.state.apples.view() });
    try builder.leaf(.{ .view = page.state.pears.view() });
    var room: [32]u8 = undefined;
    const text = std.fmt.bufPrint(&room, "{d} in all", .{apples + pears}) catch unreachable;
    try builder.leaf(.{ .text = .{ .bytes = text, .style = theme.text } });
    try add_button(builder, 1, "Clear", context.on(.clear));
    builder.close();
}
```

The page reads its counters with `context.read`, and that does not make it listen to them. So each counter has
a handler to call when it changes, and the page says `notify`:

<!-- from examples/guide/model.zig -->
```zig
pub fn changed(_: *Page, context: *Context) void {
    context.notify();
}
```

The controls of gpuzi work in the same way: `on_press`, `on_change` and the others are handlers in their
state, and you give them.

## Changing another entity

`context.lease` gives the right to change an entity, until `release`:

<!-- from examples/guide/model.zig -->
```zig
pub fn clear(page: *Page, context: *Context) void {
    for ([_]gpuzi.Entity(Counter){ page.state.apples, page.state.pears }) |counter| {
        var lease = context.lease(counter) orelse continue;
        defer lease.release();
        lease.value.state.count = 0;
        lease.context.notify();
    }
    context.notify();
}
```

`lease.context` is the context of that entity, so `lease.context.notify()` marks the counter and
`context.notify()` marks the page.

An entity can be leased once at a time, and it is leased while one of its functions runs. So a handler that
leases its own entity stops the program. Use the pointer that the handler got. If the entity may be the one
that called you, use `context.tell`.

Outside of a handler, for example in `main`, the `ui` does the same:

<!-- from examples/guide/model.zig -->
```zig
fn show_page(ui: *gpuzi.Ui) !void {
    const apples = try ui.create(Counter, .{});
    const pears = try ui.create(Counter, .{});
    const page = try ui.create(Page, .{ .state = .{ .apples = apples, .pears = pears } });
    // The counters exist before the page, so they hear of it now.
    for ([_]gpuzi.Entity(Counter){ apples, pears }) |counter| {
        var lease = ui.lease(counter).?;
        defer lease.release();
        lease.value.state.on_change = page.on(.changed);
    }
    ui.show(page);
}
```

## Making and destroying

`context.create(T, value)` makes an entity, and gives `error.EntitiesFull` when there are as many as the list
allows. If it fails, what `value.data` has is still yours to free. `context.destroy(entity)` frees one.

Nobody destroys an entity because it is not shown any more. If you make one for each open document, destroy
it when the document closes. All of those that are left end with `ui.deinit`.

What an entity made for itself, and nobody else knows of, goes with it: write `before_destroy(*T, *Context(T))`
and call `context.destroy` there. It runs right before the entity goes. Meanwhile others may read it, and
`context.lease` of it gives null.
