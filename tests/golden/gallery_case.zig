//! The gallery of phase 6 as somebody left it after using it: things checked and chosen, and
//! words in the field and in the area. At the size of its window, which is larger than the other
//! cases.

const std = @import("std");
const gpu = @import("gpu");
const gpuzi = @import("gpuzi");
const scene = @import("scene");
const files = @import("test_fonts");
const view = @import("gallery_view");

pub const name = "gallery";
pub const width: u32 = view.size.width;
pub const height: u32 = view.size.height;
pub const background = view.background;

pub fn build(target: *scene.Scene, glyphs: *gpu.Glyphs) !void {
    const gpa = std.heap.page_allocator;
    var options = view.options;
    options.fonts = .{ .families = &.{.{ .name = "sans", .bytes = files.latin }} };
    var ui: gpuzi.Ui = try .init(gpa, options);
    defer ui.deinit(gpa);
    const gallery = try view.create_gallery(&ui, gpa);
    const s = ui.read(gallery).?.state;
    {
        var lease = ui.lease(gallery).?;
        defer lease.release();
        lease.value.state.pressed = 3;
        lease.value.state.submitted = 1;
    }
    {
        var check_box = ui.lease(s.check_box).?;
        defer check_box.release();
        check_box.value.state.is_on = true;
        var radio = ui.lease(s.radio).?;
        defer radio.release();
        radio.value.state.chosen = 1;
        var slider = ui.lease(s.slider).?;
        defer slider.release();
        slider.value.state.value = 65;
        var select = ui.lease(s.select).?;
        defer select.release();
        select.value.state.chosen = 3;
    }
    {
        var lease = ui.lease(s.field).?;
        defer lease.release();
        try lease.value.set_text(&lease.context, "Ada Lovelace");
    }
    {
        var lease = ui.lease(s.area).?;
        defer lease.release();
        const notes = "Bring the notes on the engine, and the tables of Bernoulli numbers";
        try lease.value.set_text(&lease.context, notes);
    }
    ui.show(gallery);
    const drawn = ui.view();
    const wish = try drawn.draw(drawn.context, .{
        .time_ns = 0,
        .geometry = .{ .size = .{ .width = width, .height = height }, .scale_120 = 120 },
        .glyphs = glyphs,
    }, target);
    if (wish != .rest) return error.LettersMissing;
}
