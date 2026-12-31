//! Takes the place of a window where there is no GPU. It keeps the last frame instead of drawing,
//! and refuses one with a glyph that it did not ask for.

const std = @import("std");
const scene = @import("scene");
const stdx = @import("stdx");
const Bitmap = @import("glyphs.zig").Bitmap;
const Damage = @import("damage.zig").Damage;
const Frame = @import("frame_schedule.zig").Frame;
const FrameSchedule = @import("frame_schedule.zig").FrameSchedule;
const Glyphs = @import("glyphs.zig").Glyphs;
const Kind = @import("glyphs.zig").Kind;
const Painter = @import("painter.zig").Painter;
const PopupDraw = @import("popups.zig").PopupDraw;
const Size = @import("frame_schedule.zig").Size;
const frames_in_flight = @import("frame_schedule.zig").frames_in_flight;
const picture_bytes = @import("picture_pixels.zig").picture_bytes;
const popups_max = @import("popups.zig").popups_max;
const assert = stdx.assert;

pub const PopupShown = struct {
    size: Size = .{ .width = 0, .height = 0 },
    offset: [2]f32 = .{ 0, 0 },
    count: u32 = 0,
    /// Of the bytes of what it drew, which is not kept.
    digest: u64 = 0,
    /// It could not be drawn the last time, so what it shows is from before.
    is_old: bool = false,
};

/// Stands for a `Picture` of the GPU.
pub const BlankPicture = struct {
    owner: *Recorder,
    size: Size,
    pixels: []u8,
    is_display_p3: bool = false,

    /// Only somebody who asks for one needs the room, and the system gives it already clear.
    const memory = std.heap.page_allocator;

    fn init(owner: *Recorder, size: Size) !BlankPicture {
        const count = picture_bytes(size) orelse return error.PictureTooLarge;
        const pixels = try stdx.reserve(memory, u8, count);
        @memset(pixels, 0);
        owner.pictures_alive += 1;
        return .{ .owner = owner, .size = size, .pixels = pixels };
    }

    pub fn deinit(picture: *BlankPicture) void {
        picture.owner.pictures_alive -= 1;
        stdx.release(memory, picture.pixels);
        picture.* = undefined;
    }

    pub fn bytes(picture: *const BlankPicture) []u8 {
        return picture.pixels;
    }
};

pub const Recorder = struct {
    schedule: FrameSchedule,
    primitives: []scene.Primitive,
    /// What the app asks between `start` and `finish`.
    glyphs: Glyphs,
    /// The pixels of the new glyphs, for each frame in flight.
    staging: []u8,
    count: u32 = 0,
    size: Size = .{ .width = 0, .height = 0 },
    /// Of the last frame.
    background: scene.Color = .transparent,
    /// The last thing drawn in each popup.
    popups: [popups_max]PopupShown = @splat(.{}),
    popup_draw_count: u32 = 0,
    /// One popup in this many finds no free image. Zero for none.
    popup_busy_every: u32 = 0,
    popup_asked_count: u32 = 0,
    frame_count: u32 = 0,
    recovery_count: u32 = 0,
    /// What goes wrong with the next frames, and with how many.
    trouble: Trouble = .window_changes,
    trouble_count: u32 = 0,
    /// No frame can start, as when the graphics card still has the last ones.
    is_busy: bool = false,
    /// Pictures of the window that were asked for, also the ones that were refused.
    picture_count: u32 = 0,
    /// Those that nobody has ended.
    pictures_alive: u32 = 0,
    refuses_pictures: bool = false,
    /// Whether each letter is looked for in the atlas after it was drawn. A tool that measures does
    /// without it: it took two of each three instructions of a frame that scrolls.
    checks_drawn: bool = true,
    /// The same for one frame in this many. Zero for none.
    busy_every: u32 = 0,
    start_count: u32 = 0,
    replaces: bool = true,
    /// The next frames find no image when they ask for one.
    late_count: u32 = 0,
    /// Every frame has its image before the app draws.
    is_image_early: bool = false,
    shows_popups: bool = true,
    /// As if a thread opened the device until the first frame.
    is_opening_first: bool = false,
    /// The largest image, as if a device had said it.
    side_max: u32 = std.math.maxInt(u32),

    pub const Started = Frame;
    pub const Trouble = enum {
        /// Too late for the frame to be seen.
        window_changes,
        device_lost,
        /// The frame is on its way when it happens, so nobody says it yet.
        device_lost_later,
    };

    pub fn init(
        allocator: std.mem.Allocator,
        size: Size,
        primitives_max: u32,
        limits: Glyphs.Limits,
    ) std.mem.Allocator.Error!Recorder {
        assert(primitives_max > 0);
        var glyphs: Glyphs = try .init(allocator, limits);
        errdefer glyphs.deinit(allocator);
        glyphs.start_small();
        const staging = try stdx.reserve(allocator, u8, limits.upload_bytes * frames_in_flight);
        errdefer stdx.release(allocator, staging);
        return .{
            .schedule = .init(size),
            .primitives = try stdx.reserve(allocator, scene.Primitive, primitives_max),
            .glyphs = glyphs,
            .staging = staging,
        };
    }

    pub fn deinit(recorder: *Recorder, allocator: std.mem.Allocator) void {
        stdx.release(allocator, recorder.staging);
        recorder.glyphs.deinit(allocator);
        stdx.release(allocator, recorder.primitives);
        recorder.* = undefined;
    }

    pub fn resize(recorder: *Recorder, size: Size) void {
        recorder.schedule.resize(size);
    }

    pub fn frame_size(recorder: *const Recorder) Size {
        return recorder.schedule.window;
    }

    pub fn limited(recorder: *const Recorder, size: Size) Size {
        return .{
            .width = @min(size.width, recorder.side_max),
            .height = @min(size.height, recorder.side_max),
        };
    }

    pub fn taken(recorder: *Recorder) void {
        recorder.schedule.taken();
    }

    pub fn replaced(recorder: *Recorder) void {
        recorder.schedule.taken();
    }

    pub fn can_replace(recorder: *const Recorder) bool {
        return recorder.replaces;
    }

    pub fn can_show_popups(recorder: *const Recorder) bool {
        return recorder.shows_popups;
    }

    pub fn start(recorder: *Recorder) !?Started {
        _ = try recorder.check();
        if (recorder.is_busy) return null;
        recorder.start_count +%= 1;
        if (recorder.busy_every > 0) {
            if (recorder.start_count % recorder.busy_every == 0) return null;
        }
        // Recover, create a swapchain and draw.
        for (0..3) |_| switch (recorder.schedule.next()) {
            .wait => return null,
            .draw => |frame| {
                for (std.enums.values(Kind)) |kind| {
                    if (recorder.glyphs.wanted_height(kind) != null) recorder.glyphs.grown(kind);
                }
                const size = recorder.glyphs.limits.upload_bytes;
                recorder.glyphs.start_frame(
                    frame.slot,
                    recorder.staging[frame.slot * size ..][0..size],
                );
                return frame;
            },
            .give_up => return error.DeviceLost,
            .recover => {
                recorder.schedule.recovery_started();
                recorder.schedule.recovered();
                recorder.glyphs.forget_all();
                recorder.recovery_count += 1;
            },
            .create_swapchain => |request| {
                recorder.schedule.swapchain_created(request.index);
                // With nothing in progress, the old one ends here.
                while (recorder.schedule.reclaim()) |_| {}
            },
        };
        return null;
    }

    pub fn is_rendering(recorder: *const Recorder) bool {
        return recorder.schedule.is_rendering();
    }

    /// The only frame that is still being drawn here is one that will never end.
    pub fn check(recorder: *Recorder) !bool {
        if (recorder.schedule.is_rendering()) recorder.schedule.device_lost();
        return !recorder.schedule.lost;
    }

    pub fn finish(
        recorder: *Recorder,
        frame: Started,
        background: scene.Color,
        content: []const scene.Primitive,
        change: Damage,
    ) !bool {
        assert(content.len <= recorder.primitives.len);
        assert(recorder.knows_of(background, content, change));
        recorder.background = background;
        if (recorder.checks_drawn) try recorder.glyphs.check_drawn(content);
        @memcpy(recorder.primitives[0..content.len], content);
        recorder.count = @intCast(content.len);
        recorder.size = recorder.frame_size();
        recorder.schedule.submitted(frame);
        recorder.glyphs.submitted(frame.slot);
        if (recorder.trouble_count > 0) {
            recorder.trouble_count -= 1;
            switch (recorder.trouble) {
                .window_changes => {
                    recorder.give_back(frame);
                    recorder.schedule.swapchain_stale();
                    return false;
                },
                .device_lost => {
                    recorder.schedule.device_lost();
                    return false;
                },
                .device_lost_later => return true,
            }
        }
        recorder.give_back(frame);
        recorder.frame_count += 1;
        return true;
    }

    /// What was not said to change must be as it was, or the screen would keep something old.
    fn knows_of(
        recorder: *const Recorder,
        background: scene.Color,
        content: []const scene.Primitive,
        change: Damage,
    ) bool {
        const before = recorder.primitives[0..recorder.count];
        const has_videos = recorder.glyphs.videos != null;
        var least: Damage = .between(before, content, has_videos);
        if (!std.meta.eql(recorder.background, background)) least = .everything;
        return std.meta.eql(change.joined(least), change);
    }

    pub fn is_opening(recorder: *const Recorder) bool {
        return recorder.is_opening_first and recorder.frame_count == 0;
    }

    pub fn paint_first(
        recorder: *const Recorder,
        pixels: []u32,
        background: scene.Color,
        content: []const scene.Primitive,
    ) bool {
        var painter: Painter = .{
            .pixels = pixels,
            .size = recorder.frame_size(),
            .order = .bgra,
            .uploads = recorder.glyphs.uploads(),
            .staging = recorder.glyphs.staging,
        };
        return painter.paint(background, content);
    }

    /// False when the compositor has all the images.
    pub fn take_image(recorder: *Recorder, _: *Started) !bool {
        if (recorder.late_count == 0) return true;
        recorder.late_count -= 1;
        return false;
    }

    pub fn has_image(recorder: *const Recorder, _: Started) bool {
        return recorder.is_image_early;
    }

    fn give_back(recorder: *Recorder, frame: Frame) void {
        recorder.schedule.rendered(frame.slot);
        recorder.glyphs.rendered(frame.slot);
        recorder.schedule.released(frame.swapchain);
    }

    /// Notes what a popup would show. Each one is drawn after the frame of the window.
    pub fn draw_popup(recorder: *Recorder, index: u32, content: PopupDraw) !bool {
        assert(index < popups_max);
        assert(!content.size.is_empty());
        try recorder.glyphs.check_submitted(content.primitives);
        recorder.popup_asked_count += 1;
        const every = recorder.popup_busy_every;
        if (every > 0 and recorder.popup_asked_count % every == 0) {
            recorder.popups[index].is_old = true;
            return false;
        }
        recorder.popups[index] = .{
            .size = content.size,
            .offset = content.offset,
            .count = @intCast(content.primitives.len),
            .digest = std.hash.Wyhash.hash(0, std.mem.sliceAsBytes(content.primitives)),
        };
        recorder.popup_draw_count += 1;
        return true;
    }

    /// As a window that could be painted, but there is nobody to paint it: every pixel is clear.
    pub fn paint(
        recorder: *Recorder,
        _: scene.Color,
        content: []const scene.Primitive,
    ) !BlankPicture {
        try recorder.glyphs.check_submitted(content);
        recorder.picture_count += 1;
        if (recorder.refuses_pictures) return error.OutOfDeviceMemory;
        return .init(recorder, recorder.frame_size());
    }

    pub fn take_duration_ns(_: *Recorder) ?u64 {
        return null;
    }

    pub fn items(recorder: *const Recorder) []const scene.Primitive {
        return recorder.primitives[0..recorder.count];
    }
};

const Page = struct {
    recorder: Recorder,
    content: scene.Scene,

    const bitmap: Bitmap = .{
        .width = 8,
        .height = 8,
        .pixels = &@as([64]u8, @splat(1)),
        .stride = 8,
    };

    fn init() !Page {
        const allocator = std.testing.allocator;
        var recorder: Recorder = try .init(allocator, .{ .width = 9, .height = 9 }, 4, .{
            .letters_side = 8,
            .letters_max = 4,
            .pictures_side = 8,
            .pictures_max = 1,
            .upload_bytes = 64,
            .uploads_max = 1,
        });
        errdefer recorder.deinit(allocator);
        return .{ .recorder = recorder, .content = try .init(allocator, 4) };
    }

    fn deinit(page: *Page) void {
        page.content.deinit(std.testing.allocator);
        page.recorder.deinit(std.testing.allocator);
    }

    fn write(page: *Page, source: scene.Rect) !void {
        try page.content.add_glyph(.{
            .bounds = .{ .x = 0, .y = 0, .width = 8, .height = 8 },
            .source = source,
            .color = .{ .red = 1, .green = 1, .blue = 1 },
        });
    }

    fn finish(page: *Page, frame: Frame) !void {
        defer page.content.clear();
        // Every frame here is taken at once.
        if (try page.recorder.finish(frame, .transparent, page.content.items(), .everything)) {
            page.recorder.taken();
        }
    }
};

test "recorder: a glyph has to be asked for in each frame that draws it" {
    var page: Page = try .init();
    defer page.deinit();
    const glyphs = &page.recorder.glyphs;
    const first = (try page.recorder.start()).?;
    const a = try glyphs.add(.letter, 'a', Page.bitmap);
    try page.write(a.source());
    try page.finish(first);

    // Its place is the same as before, and belongs to another one.
    const second = (try page.recorder.start()).?;
    const b = try glyphs.add(.letter, 'b', Page.bitmap);
    try page.write(b.source());
    try page.finish(second);

    const third = (try page.recorder.start()).?;
    try page.write(a.source());
    try std.testing.expectError(error.GlyphNotInAtlas, page.finish(third));
    try std.testing.expectEqual(null, glyphs.find(.letter, 'a'));
}

test "recorder: a glyph is drawn whole and at its size" {
    var page: Page = try .init();
    defer page.deinit();
    const frame = (try page.recorder.start()).?;
    const a = try page.recorder.glyphs.add(.letter, 'a', Page.bitmap);
    var source = a.source();
    source.width = 4;
    try page.write(source);
    try std.testing.expectError(error.GlyphCut, page.finish(frame));
    source = a.source();
    source.x = 1;
    try page.write(source);
    try std.testing.expectError(error.GlyphNotInAtlas, page.finish(frame));
    try page.content.add_glyph(.{
        .bounds = .{ .x = 0, .y = 0, .width = 8, .height = 9 },
        .source = a.source(),
        .color = .{ .red = 1, .green = 1, .blue = 1 },
    });
    try std.testing.expectError(error.GlyphStretched, page.finish(frame));
    try page.write(a.source());
    try page.finish(frame);
    try std.testing.expectEqual(1, page.recorder.frame_count);
}

test "recorder: after a lost device every glyph has to be added again" {
    var page: Page = try .init();
    defer page.deinit();
    const glyphs = &page.recorder.glyphs;
    const first = (try page.recorder.start()).?;
    const a = try glyphs.add(.letter, 'a', Page.bitmap);
    page.recorder.trouble = .device_lost;
    page.recorder.trouble_count = 1;
    try page.write(a.source());
    try page.finish(first);
    page.recorder.taken();

    const second = (try page.recorder.start()).?;
    try std.testing.expectEqual(1, page.recorder.recovery_count);
    try std.testing.expectEqual(null, glyphs.find(.letter, 'a'));
    try page.write(a.source());
    try std.testing.expectError(error.GlyphNotInAtlas, page.finish(second));
}
