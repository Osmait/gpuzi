//! The popups of a window of a Mac (ADR 0038). Each one has its own layer, and draws its part of
//! the scene after the frame of the window, with the glyphs of the window. They are not paced: the
//! window is.

const stdx = @import("stdx");
const Device = @import("device.zig").Device;
const Id = objc.Id;
const NamedVideos = @import("renderer.zig").NamedVideos;
const PopupDraw = @import("../popups.zig").PopupDraw;
const Renderer = @import("renderer.zig").Renderer;
const Size = @import("../frame_schedule.zig").Size;
const frames_in_flight = @import("../frame_schedule.zig").frames_in_flight;
const objc = stdx.objc;
const prepare_layer = @import("window.zig").prepare_layer;
const send = objc.send;
const set_image_size = @import("window.zig").set_image_size;
const assert = stdx.assert;

pub const Popup = struct {
    size: Size = .{ .width = 0, .height = 0 },
    /// Each turn uses the next slot.
    turn: u32 = 0,

    /// Returns false when it could not be drawn now, and then it shows its last image.
    pub fn draw(
        popup: *Popup,
        device: *const Device,
        renderer: *Renderer,
        index: u32,
        colors: stdx.Colors,
        content: PopupDraw,
        videos: NamedVideos,
    ) Renderer.Error!bool {
        assert(!content.size.is_empty());
        const pool: objc.Pool = .start();
        defer pool.end();
        const layer: Id = @ptrCast(content.surface);
        // Each popup that opens brings a new layer, perhaps where the last one was in memory. And
        // one that is open has the device that was there before, when that one was lost.
        const is_new = send(Id, layer, "device", .{}) != device.handle;
        if (is_new) prepare_layer(layer, device, colors);
        if (is_new or popup.size.width != content.size.width or
            popup.size.height != content.size.height)
        {
            set_image_size(layer, content.size);
            popup.size = content.size;
        }
        const slot = index * frames_in_flight + popup.turn;
        try renderer.wait_popup(slot);
        const drawable = send(Id, layer, "nextDrawable", .{}) orelse return false;
        try renderer.draw_popup(slot, .{
            .texture = send(Id, drawable, "texture", .{}),
            .size = content.size,
            .offset = content.offset,
            .after = .{ .present = drawable },
            // Its corners are round, so what is around them has to be seen through.
        }, .transparent, videos, content.primitives);
        popup.turn = (popup.turn + 1) % frames_in_flight;
        return true;
    }
};
