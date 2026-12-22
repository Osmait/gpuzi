//! The editor of notes of phase 8 (G8.1): a note with every style and a word selected, the title
//! bar that the app draws, and a menu open. At the size of its window.

const std = @import("std");
const gpu = @import("gpu");
const gpuzi = @import("gpuzi");
const scene = @import("scene");
const files = @import("test_fonts");
const view = @import("notes_view");

pub const name = "notes";
pub const width: u32 = view.size.width;
pub const height: u32 = view.size.height;
pub const background = view.background;

const note =
    \\# The engine
    \\A note is **plain** text, and _some_ marks ~~hide~~ change it.
    \\
    \\## Numbers of Bernoulli
    \\- The table goes in `notes/g.md`
    \\- Ask Charles, see https://ziglang.org
    \\
    \\### Later
    \\Cards for the loom, which are a good deal longer than the line that they were given here.
;

pub fn build(target: *scene.Scene, glyphs: *gpu.Glyphs) !void {
    const gpa = std.heap.page_allocator;
    const room: view.Room = .{ .notes_max = 32, .note_bytes_max = 4 << 10 };
    const latin: gpuzi.FontFamily = .{ .name = "sans", .bytes = files.latin };
    var options = view.options(room);
    options.fonts = .{ .families = &.{ latin, latin, latin, latin } };
    var ui: gpuzi.Ui = try .init(gpa, options);
    defer ui.deinit(gpa);
    const other = "- One more\nwith a second line that does not fit in its row";
    var given: [16][]const u8 = @splat(other);
    given[0] = note;
    given[2] = "";
    const notes = try view.create(&ui, gpa, room, &given);
    const store = &ui.store;
    const s = store.read(notes).?.state;
    {
        var area = store.lease(s.area).?;
        defer area.release();
        const start = std.mem.indexOf(u8, note, "text").?;
        area.value.data.editor.press(@intCast(start), false);
        area.value.data.editor.press(@intCast(start + 4), true);
    }
    {
        var menu = store.lease(s.format).?;
        defer menu.release();
        menu.value.open(&menu.context);
    }
    ui.show(notes);
    const drawn = ui.view();
    const wish = try drawn.draw(drawn.context, .{
        .time_ns = 0,
        .geometry = .{
            .size = .{ .width = width, .height = height },
            .scale_120 = 120,
            .state = .{ .has_title_bar = false, .has_own_edges = true },
        },
        .glyphs = glyphs,
    }, target);
    if (wish != .rest) return error.LettersMissing;
}
