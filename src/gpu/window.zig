//! Shows frames in a window. `FrameSchedule` decides; this file does it and reports back what the
//! GPU and the compositor say through fences.
//!
//! When the device or the surface is lost, all of it is created again (A13). The caller only sees
//! that a frame was lost, unless it keeps happening.

const std = @import("std");
const vk = @import("vulkan");
const scene = @import("scene");
const stdx = @import("stdx");
const Damage = @import("damage.zig").Damage;
const Device = @import("device.zig").Device;
const Frame = @import("frame_schedule.zig").Frame;
const FrameSchedule = @import("frame_schedule.zig").FrameSchedule;
const Glyphs = @import("glyphs.zig").Glyphs;
const Painter = @import("painter.zig").Painter;
const Picture = @import("picture.zig").Picture;
const Popup = @import("popups.zig").Popup;
const PopupDraw = @import("popups.zig").PopupDraw;
const picture_slot = @import("renderer.zig").picture_slot;
const popups_max = @import("popups.zig").popups_max;
const Renderer = @import("renderer.zig").Renderer;
const Size = @import("frame_schedule.zig").Size;
const Swapchain = @import("swapchain.zig").Swapchain;
const is_lost = @import("device.zig").is_lost;
const frames_in_flight = @import("frame_schedule.zig").frames_in_flight;
const swap_red_and_blue = @import("picture_pixels.zig").swap_red_and_blue;
const swapchains_max = @import("frame_schedule.zig").swapchains_max;
const assert = stdx.assert;

const formats_max = 64;
const present_modes_max = 16;
const images_wanted = 3;
/// On the screen, leaving it, waiting for it, and the one that takes the place of that one. With
/// less, replacing a frame could wait for the compositor.
const images_replacing = 4;
const acquire_wait_max_ns = std.time.ns_per_s;
/// The window may change again while a swapchain is being created. Then the frame waits.
const attempts_max = 3;

pub const Window = struct {
    device: *Device,
    options: Options,
    schedule: FrameSchedule,
    surface: vk.SurfaceKHR = .null,
    format: vk.SurfaceFormatKHR = undefined,
    present_mode: vk.PresentModeKHR = .fifo_khr,
    /// Null when each one would wait for the compositor.
    popup_mode: ?vk.PresentModeKHR = null,
    renderer: ?Renderer = null,
    /// What the app asks between `start` and `finish`. Outlives the device, but not its content.
    glyphs: Glyphs,
    swapchains: [swapchains_max]Swapchain = @splat(.{}),
    acquired: [frames_in_flight]vk.Semaphore = @splat(.null),
    durations: [frames_in_flight]?u64 = @splat(null),
    /// Each one is drawn after a frame of the window (ADR 0038).
    popups: [popups_max]Popup = @splat(.{}),
    /// Not null until the device is open, which only the first window waits for.
    opening: ?Opening = null,
    /// Where the glyphs of the first frame wait for the memory of the device.
    early_staging: []u8 = &.{},
    /// The last time that an image was asked for, none came.
    is_image_late: bool = false,
    /// What changed since the last frame that the compositor surely took. One that another took
    /// the place of may never have reached it. Null when nothing is known of what it has.
    untold: ?Damage = null,

    /// Why the device, or what a window needs of it, did not open. Most of them are what Vulkan
    /// may answer. They have names so that a thread can leave one here, and the compiler says when
    /// one is missing.
    pub const OpenError = error{
        CompressionExhaustedEXT,
        DeviceLost,
        ExtensionNotPresent,
        FeatureNotPresent,
        FragmentationEXT,
        FragmentedPool,
        IncompatibleDriver,
        InitializationFailed,
        InvalidExternalHandle,
        InvalidOpaqueCaptureAddressKHR,
        InvalidShaderNV,
        LayerNotPresent,
        MemoryMapFailed,
        NoSuitableDevice,
        NoSuitableFormat,
        NoSuitableMemory,
        OutOfDeviceMemory,
        OutOfHostMemory,
        OutOfPoolMemory,
        SurfaceLostKHR,
        TooManyObjects,
        Unknown,
        VulkanMissing,
    };

    /// The first frame is drawn while a thread opens the device (ADR 0083).
    const Opening = struct {
        /// Null when there is none to have, and then the first frame does the work.
        thread: ?std.Thread = null,
        /// Written by the thread, and read when it ended.
        failure: ?OpenError = null,
        has_ended: std.atomic.Value(bool) = .init(false),
    };

    pub const Options = struct {
        /// The `wl_surface`, or the number of the window in X11. It must outlive this.
        surface: *anyopaque,
        size: Size,
        /// The compositor can show only a part of an image, which is `frame_size`.
        crops: bool = false,
        /// What is behind the window is seen through it, where the compositor can.
        is_clear: bool = false,
        primitives_max: u32,
        glyphs: Glyphs.Limits = .{},
        smoothing: stdx.Smoothing = .gray,
        /// What the numbers of what is drawn are. The driver tells the desktop, and where that is
        /// not possible the last shader turns them into those of sRGB.
        colors: stdx.Colors = .srgb,
        /// Without it, `take_duration_ns` is always null, and nothing is asked of the driver.
        times_frames: bool = false,

        fn has_stripes(options: *const Options) bool {
            return options.smoothing == .stripes and !options.is_clear;
        }
    };

    /// A frame that only needs its image and its content.
    pub const Started = struct {
        /// Null while the device opens.
        frame: ?Frame,
        /// Null until `take_image`, because a frame that changes nothing needs none (ADR 0150).
        image: ?u32 = null,
    };

    /// The first window, with a device that was only prepared. The first frame opens it, or waits
    /// for `start_opening`. It is replaced when it is lost, so nothing else may be built on it.
    pub fn init(
        allocator: std.mem.Allocator,
        device: *Device,
        options: Options,
    ) std.mem.Allocator.Error!Window {
        assert(!device.is_open);
        assert(device.windows_count == 0);
        var glyphs: Glyphs = try .init(allocator, options.glyphs);
        glyphs.start_small();
        errdefer glyphs.deinit(allocator);
        glyphs.is_striped = options.has_stripes();
        const staging = try stdx.reserve(allocator, u8, options.glyphs.upload_bytes);
        device.windows_count = 1;
        return .{
            .device = device,
            .options = options,
            .schedule = .init(options.size),
            .glyphs = glyphs,
            .opening = .{},
            .early_staging = staging,
        };
    }

    /// Opens it in a thread, which ends with the first frame. The window may not move from here on.
    /// Without a thread the app still starts, only later.
    pub fn start_opening(window: *Window) void {
        const opening = &window.opening.?;
        assert(opening.thread == null);
        opening.thread = std.Thread.spawn(.{}, open_in_thread, .{window}) catch null;
    }

    /// It writes only what nobody else touches until it ended.
    fn open_in_thread(window: *Window) void {
        const opening = &window.opening.?;
        window.open() catch |failure| {
            opening.failure = failure;
        };
        opening.has_ended.store(true, .release);
    }

    fn open(window: *Window) OpenError!void {
        // It is open after an attempt that failed later than that.
        if (!window.device.is_open) try window.device.open();
        try window.create_objects();
    }

    /// Waits until the device is open, and opens it if nobody does. Doing it again after a failure
    /// tries once more.
    pub fn need_open(window: *Window) !void {
        const opening = &(window.opening orelse return);
        if (opening.thread) |thread| {
            thread.join();
            opening.thread = null;
            opening.has_ended = .init(false);
            const failure = opening.failure;
            opening.failure = null;
            if (failure) |some| return some;
        } else try window.open();
        window.opening = null;
        window.allow_room();
        window.schedule.resize(window.device.limited(window.options.size));
    }

    /// Whether a thread is still busy with the device, which takes much longer than a frame.
    pub fn is_opening(window: *const Window) bool {
        const opening = &(window.opening orelse return false);
        return opening.thread != null and !opening.has_ended.load(.acquire);
    }

    /// The frame that is being built, without the device that it waits for (ADR 0159). False for
    /// one that only the device can draw.
    pub fn paint_first(
        window: *const Window,
        pixels: []u32,
        background: scene.Color,
        content: []const scene.Primitive,
    ) bool {
        // How the desktop shows other colors is not known until the device is open.
        if (window.options.colors != .srgb) return false;
        var painter: Painter = .{
            .pixels = pixels,
            .size = window.frame_size(),
            .order = .bgra,
            .uploads = window.glyphs.uploads(),
            .staging = window.early_staging,
        };
        return painter.paint(background, content);
    }

    /// For a frame that will be shown, before anything is said to the compositor about it. The
    /// first one waits here for the device. Returns false when there is no image now, and then
    /// `finish` must not follow.
    pub fn take_image(window: *Window, started: *Started) !bool {
        return window.try_take_image(started) catch |failure| {
            if (!is_lost(failure)) return failure;
            // The recovery opens it, also when it was never open.
            window.opening = null;
            window.schedule.device_lost();
            return false;
        };
    }

    /// Whether it has its image before `take_image`. Then `finish` must follow, because only a
    /// frame that is shown gives the image back.
    pub fn has_image(_: *const Window, started: Started) bool {
        return started.image != null;
    }

    fn try_take_image(window: *Window, started: *Started) !bool {
        if (started.frame == null) {
            try window.need_open();
            started.frame = try window.choose_frame() orelse return false;
            const slot = started.frame.?.slot;
            const wanted = window.glyphs.staging_wanted;
            window.glyphs.move_staging(window.renderer.?.staging(slot, wanted));
        }
        return window.find_image(started);
    }

    /// False when the compositor has all of them, or the window goes on changing.
    fn find_image(window: *Window, started: *Started) !bool {
        if (started.image != null) return true;
        for (0..attempts_max) |_| switch (try window.acquire(started.frame.?)) {
            .image => |image| {
                started.image = image.index;
                return true;
            },
            .late => return false,
            .outdated => {
                window.schedule.swapchain_stale();
                const next = try window.choose_frame() orelse return false;
                assert(next.slot == started.frame.?.slot);
                started.frame = next;
            },
        };
        return false;
    }

    /// With glyphs reserved before, for a window that opens while the app runs (ADR 0041).
    pub fn attach(device: *Device, options: Options, glyphs: Glyphs) !Window {
        var window: Window = .{
            .device = device,
            .options = options,
            .schedule = .init(device.limited(options.size)),
            .glyphs = glyphs,
        };
        window.glyphs.is_striped = options.has_stripes();
        window.allow_room();
        try window.create_objects();
        device.windows_count += 1;
        return window;
    }

    /// Ends the objects of a window that closes, before its surface goes. Its glyphs are given
    /// back for the next one.
    pub fn detach(window: *Window) Glyphs {
        // After a recovery that failed there may be no device, and then no objects either.
        if (window.device.is_open) window.destroy_objects();
        window.device.windows_count -= 1;
        var glyphs = window.glyphs;
        glyphs.forget_all();
        window.* = undefined;
        return glyphs;
    }

    /// The only place, with a recovery, where waiting for the whole GPU is right.
    pub fn deinit(window: *Window, allocator: std.mem.Allocator) void {
        if (window.opening) |opening| if (opening.thread) |thread| thread.join();
        stdx.release(allocator, window.early_staging);
        var glyphs = window.detach();
        glyphs.deinit(allocator);
    }

    fn create_objects(window: *Window) !void {
        assert(window.renderer == null);
        const device = window.device;
        errdefer window.destroy_objects();
        window.surface = try device.create_surface(window.options.surface);
        window.format = try choose_format(device, window.surface, window.options.colors);
        const modes = try choose_present_modes(device, window.surface);
        window.present_mode = modes.window;
        window.popup_mode = modes.popup;
        window.renderer = try .init(device, window.format.format, .{
            .primitives_max = window.options.primitives_max,
            .glyphs = window.options.glyphs,
            .smoothing = window.options.smoothing,
            .narrows = window.options.colors == .display_p3 and
                window.format.color_space == .srgb_nonlinear_khr,
            .times_frames = window.options.times_frames,
            .maker = &device.maker,
            .lines = &device.lines,
        });
        for (&window.acquired) |*semaphore| {
            semaphore.* = try device.handle.createSemaphore(&.{}, null);
        }
    }

    /// Also after a `create_objects` that stopped half way, and when there is nothing to destroy.
    fn destroy_objects(window: *Window) void {
        const handle = window.device.handle;
        // After a lost device nothing is in use either, so closing goes on.
        handle.deviceWaitIdle() catch {};
        window.wait_released();
        for (&window.swapchains) |*swapchain| window.destroy_swapchain(swapchain);
        for (&window.popups) |*popup| popup.destroy(window.device);
        for (&window.acquired) |*semaphore| {
            handle.destroySemaphore(semaphore.*, null);
            semaphore.* = .null;
        }
        if (window.renderer) |*renderer| renderer.deinit();
        window.renderer = null;
        window.device.instance.destroySurfaceKHR(window.surface, null);
        window.surface = .null;
        window.durations = @splat(null);
    }

    fn wait_released(window: *Window) void {
        for (&window.swapchains) |*swapchain| {
            // The others were waiting during the same second, so they get no more time. Then
            // destroying them is still the best that can be done.
            swapchain.wait_released(window.device) catch return;
        }
    }

    /// Creates everything again, from the connection to the device on. After a failure there may be
    /// no device left, and trying again is still possible.
    fn recover(window: *Window) !void {
        // The other windows would keep objects of the device that is gone.
        if (window.device.windows_count > 1) return error.DeviceLost;
        window.schedule.recovery_started();
        window.untold = null;
        window.glyphs.forget_all();
        if (window.device.is_open) window.destroy_objects();
        try window.device.reopen();
        try window.create_objects();
        window.schedule.recovered();
        window.allow_room();
        window.schedule.resize(window.device.limited(window.options.size));
    }

    /// Another device may have another limit.
    fn allow_room(window: *Window) void {
        window.schedule.side_max = if (window.options.crops) window.device.side_max else null;
    }

    /// The part of its image that the next frame draws, from the first corner.
    pub fn frame_size(window: *const Window) Size {
        return window.schedule.window;
    }

    /// As much of this size as an image of its device can have.
    pub fn limited(window: *const Window, size: Size) Size {
        return window.device.limited(size);
    }

    pub fn resize(window: *Window, size: Size) void {
        window.options.size = size;
        // Another thread may be opening the device now, so nobody looks at it here. The size is
        // looked at again when it ends.
        if (window.opening != null) return window.schedule.resize(size);
        // Without a device its limit is unknown. The recovery looks at the size again.
        if (window.device.is_open) window.schedule.resize(window.device.limited(size));
    }

    /// Whether what is behind is seen, from the next frame on. Letters with stripes are only right
    /// over something that is known.
    pub fn set_clear(window: *Window, is_clear: bool) void {
        if (window.options.is_clear == is_clear) return;
        window.options.is_clear = is_clear;
        window.glyphs.is_striped = window.options.has_stripes();
        window.schedule.replace();
    }

    /// Whether a new frame takes the place of the one that waits to be shown (ADR 0032). If not,
    /// it would only wait behind it.
    pub fn can_replace(window: *const Window) bool {
        return window.present_mode == .mailbox_khr;
    }

    /// Whether what floats may have images of its own. Only with a mode that never waits for the
    /// compositor (ADR 0094).
    pub fn can_show_popups(window: *const Window) bool {
        return window.popup_mode != null;
    }

    /// The compositor took a frame.
    pub fn taken(window: *Window) void {
        window.schedule.taken();
        // It has all that was told. When it is not known what it has, that stays so.
        if (window.schedule.waiting_count == 0 and window.untold != null) window.untold = .nothing;
    }

    /// A newer frame takes the place of the one that waits, which may never reach the compositor.
    pub fn replaced(window: *Window) void {
        window.schedule.taken();
    }

    /// Null when there is nothing to do yet. Otherwise `take_image` and `finish` may follow, or
    /// another `start` when the frame turned out to change nothing.
    pub fn start(window: *Window) !?Started {
        if (window.opening != null) {
            if (window.schedule.window.is_empty()) return null;
            window.glyphs.start_frame(window.schedule.slot_next, window.early_staging);
            return .{ .frame = null };
        }
        return window.try_start() catch |failure| {
            if (!is_lost(failure)) return failure;
            // Nothing will open it again while other windows draw with it.
            const is_shared = window.device.windows_count > 1;
            if (window.schedule.lost and is_shared) return failure;
            // After too many losses in a row the caller has to know.
            if (window.schedule.next() == .give_up) return failure;
            window.schedule.device_lost();
            return null;
        };
    }

    fn try_start(window: *Window) !?Started {
        if (!window.schedule.lost) try window.listen();
        const frame = try window.choose_frame() orelse return null;
        var started: Started = .{ .frame = frame };
        // Who was late once would be again, after the app did its part for nothing.
        if (window.is_image_late and !try window.find_image(&started)) return null;
        const slot = frame.slot;
        window.renderer.?.grow(&window.glyphs);
        window.renderer.?.choose_lines(&window.glyphs);
        const wanted = window.glyphs.staging_wanted;
        window.glyphs.start_frame(slot, window.renderer.?.staging(slot, wanted));
        return started;
    }

    fn choose_frame(window: *Window) !?Frame {
        for (0..attempts_max) |_| switch (window.schedule.next()) {
            .wait => return null,
            .recover => try window.recover(),
            .give_up => return error.DeviceLost,
            .create_swapchain => |request| {
                const size = request.size;
                const now = Swapchain.look(window.device, window.surface, size) catch |failure| {
                    // The app hears its new size soon, and draws then.
                    if (failure == error.SizeChanged) return null;
                    return failure;
                };
                const old = if (request.old) |index| window.swapchains[index].handle else .null;
                errdefer window.schedule.swapchain_failed();
                try window.create_swapchain(request.index, size, now, old);
                window.schedule.swapchain_created(request.index);
            },
            .draw => |frame| return frame,
        };
        return null;
    }

    /// `change` is what is different from the last frame that `finish` accepted. Returns false if
    /// the frame will not be seen, because the window changed too late or the device was lost.
    pub fn finish(
        window: *Window,
        started: Started,
        background: scene.Color,
        content: []const scene.Primitive,
        change: Damage,
    ) !bool {
        assert(!window.schedule.lost);
        return window.try_finish(started, background, content, change) catch |failure| {
            if (!is_lost(failure)) return failure;
            window.schedule.device_lost();
            return false;
        };
    }

    fn try_finish(
        window: *Window,
        started: Started,
        background: scene.Color,
        content: []const scene.Primitive,
        change: Damage,
    ) !bool {
        const frame = started.frame.?;
        const swapchain = &window.swapchains[frame.swapchain];
        const image = &swapchain.images[started.image.?];
        const before: Damage = window.untold orelse .everything;
        const untold = before.joined(change);
        window.untold = null;
        // Whatever happens next, the compositor was already promised a frame and will answer.
        window.schedule.submitted(frame);
        try window.renderer.?.draw(frame.slot, .{
            .image = image.handle,
            .view = image.view,
            .size = window.frame_size(),
            .whole = swapchain.size,
            .after = .{ .present = .{
                .wait = window.acquired[frame.slot],
                .signal = image.rendered,
            } },
        }, window.glyphs.to_draw(background, content));
        // Not before, because until the GPU has the new glyphs they can still be lost.
        window.glyphs.submitted(frame.slot);
        const area = untold.area_in(window.frame_size());
        const is_seen = try swapchain.present(window.device, started.image.?, area);
        if (is_seen) window.untold = untold else window.schedule.swapchain_stale();
        return is_seen;
    }

    /// Draws a popup after a frame that `finish` accepted. Returns false when it keeps the last
    /// image it showed, which the next frame draws again.
    pub fn draw_popup(window: *Window, index: u32, content: PopupDraw) !bool {
        assert(index < popups_max);
        assert(window.can_show_popups());
        if (window.schedule.lost) return false;
        const popup = &window.popups[index];
        const renderer = &window.renderer.?;
        const mode = window.popup_mode.?;
        const device = window.device;
        return popup.draw(device, renderer, index, window.format, mode, content) catch |failure| {
            if (failure == error.SizeChanged) return false;
            if (!is_lost(failure)) return failure;
            window.schedule.device_lost();
            return false;
        };
    }

    /// What a frame that `finish` accepted had, painted again into a picture with what floats over
    /// it. Waits for the GPU. Whoever calls ends the picture, which does not need the window.
    pub fn paint(
        window: *Window,
        background: scene.Color,
        content: []const scene.Primitive,
    ) !Picture {
        // What floats in it may have lost it after that frame.
        if (window.schedule.lost) return error.DeviceLost;
        return window.try_paint(background, content) catch |failure| {
            if (is_lost(failure)) window.schedule.device_lost();
            return failure;
        };
    }

    fn try_paint(
        window: *Window,
        background: scene.Color,
        content: []const scene.Primitive,
    ) !Picture {
        const device = window.device;
        const renderer = &window.renderer.?;
        var picture: Picture = try .init(device, window.frame_size(), window.format.format);
        errdefer picture.deinit();
        try renderer.draw_popup(picture_slot, .{
            .image = picture.image,
            .view = picture.view,
            .size = picture.size,
            .after = .{ .copy_to = picture.pixels.handle },
        }, background, content);
        // It may not end while the GPU still draws in it. A device that is lost has stopped.
        errdefer device.handle.deviceWaitIdle() catch {};
        try renderer.wait_popup(picture_slot);
        if (window.format.format == .b8g8r8a8_unorm) swap_red_and_blue(picture.bytes());
        picture.is_display_p3 = window.format.color_space == .display_p3_nonlinear_ext;
        return picture;
    }

    /// Whether the GPU still works on a frame. While it does, ask `check` from time to time.
    pub fn is_rendering(window: *const Window) bool {
        return window.schedule.is_rendering();
    }

    /// Hears about the frames in progress. Returns false if the device was lost, and with it
    /// perhaps what is on the screen.
    pub fn check(window: *Window) !bool {
        if (window.schedule.lost) return false;
        window.listen() catch |failure| {
            if (!is_lost(failure)) return failure;
            window.schedule.device_lost();
            return false;
        };
        return true;
    }

    /// How long the GPU took for a frame that finished since the last call.
    pub fn take_duration_ns(window: *Window) ?u64 {
        for (&window.durations) |*duration| {
            const value = duration.* orelse continue;
            duration.* = null;
            return value;
        }
        return null;
    }

    /// Asks the fences without waiting, and destroys what nobody uses.
    fn listen(window: *Window) !void {
        for (window.schedule.slots, 0..) |swapchain, index| {
            if (swapchain == null) continue;
            const slot: u32 = @intCast(index);
            const renderer = &window.renderer.?;
            if (!try renderer.is_finished(slot)) continue;
            if (window.options.times_frames) {
                window.durations[slot] = try renderer.duration_ns(slot);
            }
            window.schedule.rendered(slot);
            window.glyphs.rendered(slot);
        }
        for (&window.swapchains, 0..) |*swapchain, index| {
            // The one that draws asks for each image when it needs it again.
            if (window.schedule.swapchains[index].state != .retired) continue;
            const count = try swapchain.collect_released(window.device);
            for (0..count) |_| window.schedule.released(@intCast(index));
        }
        for (0..swapchains_max) |_| {
            const index = window.schedule.reclaim() orelse break;
            window.destroy_swapchain(&window.swapchains[index]);
        }
    }

    fn acquire(window: *Window, frame: Frame) !Swapchain.Acquired {
        const swapchain = &window.swapchains[frame.swapchain];
        // Who was late once is only asked, so that the app hears its events meanwhile.
        const wait_ns = if (window.is_image_late) Swapchain.ask_ns else acquire_wait_max_ns;
        const semaphore = window.acquired[frame.slot];
        const acquired = try swapchain.acquire(window.device, semaphore, wait_ns);
        if (acquired != .outdated) window.is_image_late = acquired == .late;
        if (acquired == .image and acquired.image.was_held) {
            window.schedule.released(frame.swapchain);
        }
        return acquired;
    }

    fn create_swapchain(
        window: *Window,
        index: u32,
        size: Size,
        capabilities: vk.SurfaceCapabilitiesKHR,
        old: vk.SwapchainKHR,
    ) !void {
        assert(window.swapchains[index].handle == .null);
        window.swapchains[index] = try .init(window.device, .{
            .surface = window.surface,
            .capabilities = capabilities,
            .format = window.format,
            .size = size,
            .is_clear = window.options.is_clear,
            .images_wanted = if (window.can_replace()) images_replacing else images_wanted,
            .mode = window.present_mode,
            .old = old,
        });
    }

    /// Its images belong to the swapchain and end with it.
    fn destroy_swapchain(window: *Window, swapchain: *Swapchain) void {
        if (window.renderer) |*renderer| {
            for (swapchain.images[0..swapchain.image_count]) |image| {
                renderer.forget_image(image.handle);
            }
        }
        swapchain.deinit(window.device);
    }
};

/// Colors are blended as they are written, like browsers do, so the format must not convert them.
fn choose_format(
    device: *const Device,
    surface: vk.SurfaceKHR,
    colors: stdx.Colors,
) !vk.SurfaceFormatKHR {
    var formats: [formats_max]vk.SurfaceFormatKHR = undefined;
    var count: u32 = formats.len;
    const instance = device.instance;
    _ = try instance.getPhysicalDeviceSurfaceFormatsKHR(device.physical, surface, &count, &formats);
    if (colors == .display_p3) {
        if (find_format(formats[0..count], .display_p3_nonlinear_ext)) |format| return format;
    }
    return find_format(formats[0..count], .srgb_nonlinear_khr) orelse error.NoSuitableFormat;
}

fn find_format(formats: []const vk.SurfaceFormatKHR, space: vk.ColorSpaceKHR) ?vk.SurfaceFormatKHR {
    for (formats) |format| {
        if (format.color_space != space) continue;
        switch (format.format) {
            .b8g8r8a8_unorm, .r8g8b8a8_unorm => return format,
            else => {},
        }
    }
    return null;
}

test "window: colors of P3 are only asked for where the desktop takes them" {
    const narrow: vk.SurfaceFormatKHR = .{
        .format = .b8g8r8a8_unorm,
        .color_space = .srgb_nonlinear_khr,
    };
    const converted: vk.SurfaceFormatKHR = .{
        .format = .b8g8r8a8_srgb,
        .color_space = .display_p3_nonlinear_ext,
    };
    const wide: vk.SurfaceFormatKHR = .{
        .format = .r8g8b8a8_unorm,
        .color_space = .display_p3_nonlinear_ext,
    };
    const all = [_]vk.SurfaceFormatKHR{ converted, narrow, wide };
    const space: vk.ColorSpaceKHR = .display_p3_nonlinear_ext;
    try std.testing.expectEqual(wide, find_format(&all, space).?);
    try std.testing.expectEqual(null, find_format(all[0..2], space));
}

/// The frame callback paces the frames in both (ADR 0002), so neither draws more than the other.
const PresentModes = struct { window: vk.PresentModeKHR, popup: ?vk.PresentModeKHR };

fn choose_present_modes(device: *const Device, surface: vk.SurfaceKHR) !PresentModes {
    var modes: [present_modes_max]vk.PresentModeKHR = undefined;
    var count: u32 = modes.len;
    const instance = device.instance;
    _ = try instance.getPhysicalDeviceSurfacePresentModesKHR(
        device.physical,
        surface,
        &count,
        &modes,
    );
    const listed = modes[0..count];
    if (std.mem.findScalar(vk.PresentModeKHR, listed, .mailbox_khr) != null) {
        return .{ .window = .mailbox_khr, .popup = .mailbox_khr };
    }
    // Some drivers have no mailbox in X11. This one does not wait either, and what it shows is
    // whole there, because a popup is only shown where somebody mixes the windows (ADR 0134).
    const is_x11 = device.options.x11_visual != null;
    const has_now = std.mem.findScalar(vk.PresentModeKHR, listed, .immediate_khr) != null;
    // For the window, the only one that every driver has.
    return .{ .window = .fifo_khr, .popup = if (is_x11 and has_now) .immediate_khr else null };
}
