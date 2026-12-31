//! Draws a scene to memory instead of a window, for tests and screenshots. Like a window, it may
//! have two frames in flight.

const std = @import("std");
const vk = @import("vulkan");
const scene = @import("scene");
const stdx = @import("stdx");
const Device = @import("device.zig").Device;
const draw_at_once = @import("at_once.zig").draw_at_once;
const Glyphs = @import("glyphs.zig").Glyphs;
const Picture = @import("picture.zig").Picture;
const LineMarker = @import("line_marker.zig").LineMarker;
const PipelineMaker = @import("pipeline_maker.zig").PipelineMaker;
const Renderer = @import("renderer.zig").Renderer;
const Size = @import("frame_schedule.zig").Size;
const frames_in_flight = @import("frame_schedule.zig").frames_in_flight;
const assert = stdx.assert;

const format: vk.Format = .r8g8b8a8_unorm;
pub const Offscreen = struct {
    /// Of an image, in pixels.
    pub const side_max = 8_192;

    /// A small GPU may have less.
    pub fn side_max_of(device: *const Device) u32 {
        return @min(side_max, device.side_max);
    }

    device: *const Device,
    size: Size,
    renderer: ?Renderer = null,
    /// What the caller asks between `start` and `submit`.
    glyphs: Glyphs,
    pictures: [frames_in_flight]?Picture = @splat(null),
    slot_next: u32 = 0,

    pub const Options = struct {
        size: Size,
        primitives_max: u32,
        glyphs: Glyphs.Limits = .{},
        smoothing: stdx.Smoothing = .gray,
        /// Turns the numbers of Display P3 into those of sRGB, for a desktop that takes no others.
        narrows: bool = false,
        /// Without it, `duration_ns` is always null.
        times_frames: bool = false,
        /// As in a window.
        maker: ?*PipelineMaker = null,
        lines: ?*LineMarker = null,
    };

    pub fn init(
        allocator: std.mem.Allocator,
        device: *const Device,
        options: Options,
    ) !Offscreen {
        const size = options.size;
        assert(!size.is_empty());
        assert(size.width <= side_max);
        assert(size.height <= side_max);
        var offscreen: Offscreen = .{
            .device = device,
            .size = size,
            .glyphs = try .init(allocator, options.glyphs),
        };
        errdefer offscreen.deinit(allocator);
        offscreen.glyphs.start_small();
        offscreen.glyphs.is_striped = options.smoothing == .stripes;
        offscreen.renderer = try .init(device, format, .{
            .primitives_max = options.primitives_max,
            .glyphs = options.glyphs,
            .smoothing = options.smoothing,
            .narrows = options.narrows,
            .times_frames = options.times_frames,
            .maker = options.maker,
            .lines = options.lines,
        });
        for (&offscreen.pictures) |*picture| picture.* = try .init(device, size, format);
        return offscreen;
    }

    /// Every frame must have been waited for.
    pub fn deinit(offscreen: *Offscreen, allocator: std.mem.Allocator) void {
        for (&offscreen.pictures) |*maybe| if (maybe.*) |*picture| picture.deinit();
        if (offscreen.renderer) |*renderer| renderer.deinit();
        offscreen.glyphs.deinit(allocator);
        offscreen.* = undefined;
    }

    /// From here until `submit` the caller may ask for glyphs. Returns the slot of the frame, whose
    /// last frame must have been waited for.
    pub fn start(offscreen: *Offscreen) u32 {
        const slot = offscreen.slot_next;
        offscreen.renderer.?.grow(&offscreen.glyphs);
        offscreen.renderer.?.choose_lines(&offscreen.glyphs);
        const wanted = offscreen.glyphs.staging_wanted;
        offscreen.glyphs.start_frame(slot, offscreen.renderer.?.staging(slot, wanted));
        return slot;
    }

    pub fn submit(
        offscreen: *Offscreen,
        slot: u32,
        background: scene.Color,
        content: []const scene.Primitive,
    ) !void {
        assert(slot == offscreen.slot_next);
        const picture = &offscreen.pictures[slot].?;
        try offscreen.renderer.?.draw(slot, .{
            .image = picture.image,
            .view = picture.view,
            .size = offscreen.size,
            .after = .{ .copy_to = picture.pixels.handle },
        }, offscreen.glyphs.to_draw(background, content));
        offscreen.glyphs.submitted(slot);
        offscreen.slot_next = (slot + 1) % frames_in_flight;
    }

    /// RGBA, row after row, colors multiplied by alpha. Valid until the slot is used again.
    pub fn wait(offscreen: *Offscreen, slot: u32) ![]const u8 {
        try offscreen.renderer.?.wait(slot);
        offscreen.glyphs.rendered(slot);
        return offscreen.pictures[slot].?.bytes();
    }

    /// All of it at once. Starts the frame too, when the caller had no glyphs to ask for.
    pub fn draw(
        offscreen: *Offscreen,
        background: scene.Color,
        content: []const scene.Primitive,
    ) ![]const u8 {
        return draw_at_once(offscreen, background, content);
    }

    /// How long the GPU took for the last frame that was waited for in this slot.
    pub fn duration_ns(offscreen: *const Offscreen, slot: u32) !?u64 {
        return offscreen.renderer.?.duration_ns(slot);
    }
};
