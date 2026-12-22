//! The chat of phase 10 (G10.1): a long message, a photo, one that moves and the chart, with some
//! older messages above. At the size of its window.

const std = @import("std");
const gpu = @import("gpu");
const gpuzi = @import("gpuzi");
const scene = @import("scene");
const files = @import("test_fonts");
const view = @import("chat_view");

pub const name = "chat";
pub const width: u32 = view.size.width;
pub const height: u32 = view.size.height;
pub const background = view.background;
/// A photo comes in pieces, a few in each frame, and here there is only one frame.
pub const glyph_limits: gpu.Glyphs.Limits = .{ .upload_bytes = 2 << 20 };

const Message = view.Message;

const messages = [_]Message{
    .{ .is_mine = false, .what = .{ .photo = 0 } },
    .{ .is_mine = true, .what = .{
        .words = "I went back the next morning, as I said I would. There was nobody. The fog " ++
            "was still in the valley, and it went away so slowly that I had time to sit down.",
    } },
    .{ .is_mine = false, .what = .chart },
    .{ .is_mine = true, .what = .{ .words = "I would have said less." } },
    .{ .is_mine = true, .what = .{ .photo = 2 } },
};

const older: [30]Message = @splat(.{ .is_mine = false, .what = .{ .words = "Older" } });

pub fn build(target: *scene.Scene, glyphs: *gpu.Glyphs) !void {
    const gpa = std.heap.page_allocator;
    var options = view.options(.{});
    options.fonts = .{ .families = &.{.{ .name = "sans", .bytes = files.latin }} };
    var ui: gpuzi.Ui = try .init(gpa, options);
    defer ui.deinit(gpa);
    ui.show(try view.create_chat(&ui, gpa, .{}, .{
        .messages = &messages,
        .before = &older,
        .chart = &.{ 0.1, 0.16, 0.13, 0.28, 0.22, 0.35, 0.47, 0.4, 0.62, 0.55, 0.74, 0.95 },
    }));
    const drawn = ui.view();
    const wish = try drawn.draw(drawn.context, .{
        .time_ns = 0,
        .geometry = .{ .size = .{ .width = width, .height = height }, .scale_120 = 120 },
        .glyphs = glyphs,
    }, target);
    if (wish != .rest) return error.PhotosMissing;
}
