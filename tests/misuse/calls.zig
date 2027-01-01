//! What an app may ask for from one of its functions, with values that make no sense. The desktop
//! is the one of a script, so nothing real is opened, copied or shown.

const std = @import("std");
const gpuzi = @import("gpuzi");
const Generator = @import("absurd.zig").Generator;

/// An element that is there or not: the keys of `Making` start above ten.
const keys_max = 60;
/// The first list of a view, when it has one.
pub const list_key = 2;

/// One of them. `Asker` has the functions that the answers go to.
pub fn ask(comptime Asker: type, context: *gpuzi.Context(Asker), absurd: Generator) void {
    const prng = absurd.prng;
    const key = 1 + prng.uintLessThan(u64, keys_max);
    const words = absurd.any([]const u8);
    switch (prng.enumValue(Call)) {
        .reveal_row => {
            const list = if (prng.boolean()) list_key else key;
            context.reveal_row(list, absurd.any(u32));
        },
        .reveal => context.reveal(key),
        .scroll_to => context.scroll_to(key, absurd.any([2]f64)),
        .move_rows => context.move_rows(key, absurd.any(gpuzi.RowsAsked)),
        .ask_focus => context.ask_focus(key),
        .look => {
            _ = context.size_of(key);
            _ = context.scroll_of(key);
            _ = context.row_place(key);
        },
        // Without a timer free nobody waits.
        .wait => _ = context.timers().after(context.on(.nothing), absurd.any(u64)) catch {},
        .repeat => {
            const period_ns = absurd.any(u64);
            const timer = context.timers().every(context.on(.nothing), period_ns) catch return;
            // One of some nanoseconds would run millions of times in each step of this.
            _ = context.timers().cancel(timer);
        },
        .move => move(absurd),
        .copy => _ = context.try_copy(words),
        .search => _ = context.keep_search(words),
        .drag => _ = context.start_drag(absurd.any(gpuzi.Dragging)),
        .command => ask_window(Asker, context, absurd.any(gpuzi.WindowCommand)),
        .load_pixels => {
            const image = context.load_pixels(absurd.any(gpuzi.Pixels)) catch return;
            context.forget_image(image);
        },
        .load_image => {
            const loaded = context.load_image(words) catch return;
            context.forget_image(loaded.image);
        },
        .notice => {
            const told = context.on(.told_notice);
            context.close_notice(context.show_notice(absurd.any(gpuzi.Notice), told));
            context.set_badge(absurd.any(u32));
        },
        .files => context.choose_files(absurd.any(gpuzi.FilesAsked), context.on(.told_files)),
        .secret => context.find_secret(words, context.on(.told_secret)),
        .link => context.open_link(words),
        .folder => context.show_in_folder(words),
        .preview => context.preview_file(words),
        .document => context.tell_document(words),
        .recent => context.add_recent_file(words),
    }
}

/// What an app moves by itself, and what it paints with where that is.
fn move(absurd: Generator) void {
    const color = absurd.any(gpuzi.Color);
    std.mem.doNotOptimizeAway(color.faded(absurd.any(f32)));
    std.mem.doNotOptimizeAway(absurd.any(gpuzi.Easing).apply(absurd.any(f32)));
    var place: gpuzi.Spring(f32) = .at_rest(absurd.any(f32));
    var fill: gpuzi.Spring(gpuzi.Color) = .at_rest(color);
    var other: gpuzi.Transition(f32) = .at_rest(absurd.any(f32));
    for (0..3) |_| {
        const now_ns = absurd.any(u64);
        place.go(absurd.any(f32), now_ns, absurd.any(gpuzi.SpringFeel));
        fill.go(absurd.any(gpuzi.Color), now_ns, absurd.any(gpuzi.SpringFeel));
        other.go(absurd.any(f32), now_ns, absurd.any(u64));
        const later_ns = now_ns +| absurd.any(u64);
        std.mem.doNotOptimizeAway(color.faded(place.value(later_ns)));
        std.mem.doNotOptimizeAway(color.faded(other.value(later_ns)));
        std.mem.doNotOptimizeAway(fill.value(later_ns));
    }
}

const Call = enum {
    reveal_row,
    reveal,
    scroll_to,
    move_rows,
    ask_focus,
    look,
    wait,
    repeat,
    move,
    copy,
    search,
    drag,
    command,
    load_pixels,
    load_image,
    notice,
    files,
    secret,
    link,
    folder,
    preview,
    document,
    recent,
};

fn ask_window(
    comptime Asker: type,
    context: *gpuzi.Context(Asker),
    command: gpuzi.WindowCommand,
) void {
    switch (command) {
        // After these the right view looks different, as it has to.
        .size, .size_min, .maximize, .full_screen, .minimize, .hide => {},
        .close, .display, .tab, .pull, .move, .layer => {},
        else => context.ask_window(command),
    }
}
