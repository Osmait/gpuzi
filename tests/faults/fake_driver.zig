//! A Vulkan driver that draws nothing. It remembers every object that exists, so it can tell when
//! one is forgotten, destroyed twice or used after its end, or when it outlives its device.
//!
//! It can also lose its device or its surface. As in a real one, every call that can say so keeps
//! saying it until another device or another surface is created.

const std = @import("std");
const vk = @import("vulkan");
const blame = @import("calls.zig").blame;
const calls = &@import("calls.zig").calls;
const fails = @import("calls.zig").fails;
const fake_wayland = @import("fake_wayland.zig");

const objects_max = 2048;
const swapchain_images = 3;
const memory_bytes = 1 << 20;
pub const image_side_max = 8_192;
/// The images of all the swapchains, and the lists of commands of all the pools. Their numbers come
/// after those of the objects.
const images_max = 64;
const commands_max = 1_024;
const images_first = 2 * objects_max;
const commands_first = images_first + images_max;
const never = std.math.maxInt(u32);

pub const Loss = enum {
    device,
    surface,

    /// The calls that may report it, says the Vulkan registry. Of those that the app uses.
    fn may_come_from(loss: Loss, name: []const u8) bool {
        const names: []const []const u8 = switch (loss) {
            .device => &.{
                "vkCreateDevice",
                "vkDeviceWaitIdle",
                "vkGetFenceStatus",
                "vkWaitForFences",
                "vkGetQueryPoolResults",
                "vkCreateSwapchainKHR",
                "vkAcquireNextImageKHR",
                "vkQueueSubmit2",
                "vkQueuePresentKHR",
            },
            .surface => &.{
                "vkGetPhysicalDeviceSurfaceCapabilitiesKHR",
                "vkGetPhysicalDeviceSurfaceFormatsKHR",
                "vkGetPhysicalDeviceSurfacePresentModesKHR",
                "vkCreateSwapchainKHR",
                "vkAcquireNextImageKHR",
                "vkQueuePresentKHR",
            },
        };
        for (names) |other| if (std.mem.eql(u8, name, other)) return true;
        return false;
    }
};

/// Which swapchain has it, and a number that no other image had. The place of an image that is gone
/// goes to the next one, as in a real driver, and with it its handle.
const Image = struct { swapchain: u32 = 0, age: u32 = 0 };

/// The image that they draw, by its place and by its age when they were recorded.
const Commands = struct { pool: u32 = 0, place: u32 = 0, age: u32 = 0 };

/// What the GPU says that each frame took.
pub const frame_ns = 1_000;

pub const Driver = struct {
    alive: [objects_max]bool = @splat(false),
    /// What each object was created from.
    owners: [objects_max]u32 = @splat(0),
    /// The side of an image, and the bytes of a buffer.
    sizes: [objects_max]u32 = @splat(0),
    /// Of the images of each swapchain.
    extents: [objects_max]vk.Extent2D = @splat(.{ .width = 0, .height = 0 }),
    /// The `wl_surface` of each surface, and of each swapchain.
    surfaces: [objects_max]?*anyopaque = @splat(null),
    /// Of each swapchain, its surface, and whether another one took its place there.
    surface_of: [objects_max]u32 = @splat(0),
    is_retired: [objects_max]bool = @splat(false),
    /// Of the fences: something that was asked for ends with it, or already did.
    is_used: [objects_max]bool = @splat(false),
    /// Which images got something from a buffer.
    copied: [objects_max]bool = @splat(false),
    /// Number 0 is the null handle.
    created: u32 = 1,
    /// The handle of a view that is gone goes to the next one too.
    is_view: [objects_max]bool = @splat(false),
    images: [images_max]Image = @splat(.{}),
    images_count: u32 = 0,
    commands: [commands_max]Commands = @splat(.{}),
    commands_count: u32 = 0,
    /// Counting the calls that acquire and present: the one that finds that the window changed.
    outdated_at: ?u32 = null,
    window_calls: u32 = 0,
    /// How many times in a row there is no free image, from this call of `window_calls` on.
    late_at: u32 = never,
    late_count: u32 = 0,
    /// Of those, how many would stop the app for longer than a moment.
    late_waits_count: u32 = 0,
    /// Counting the waits for the GPU or the compositor: the one that takes too long.
    stuck_at: u32 = never,
    stuck_calls: u32 = 0,
    /// The memory of the GPU has no room. The one of the computer does.
    first_memory_is_full: bool = false,
    /// The compositor says late that it does not need an image any more, so only waiting tells.
    presents_end_late: bool = false,
    is_presenting: [objects_max]bool = @splat(false),
    /// The compositor keeps the image that a surface shows until it gets another one.
    keeps_shown: bool = false,
    /// Of the fence of a presentation, the surface that still shows it.
    shown_in: [objects_max]?*anyopaque = @splat(null),
    /// Of a swapchain, its last image that was shown.
    shown_image: [objects_max]?u32 = @splat(null),
    /// Of a swapchain, whether somebody has an image of it that was not presented yet.
    is_taken: [objects_max]bool = @splat(false),
    /// Whether it knows `VK_KHR_incremental_present`, and what the last presentation said with it.
    knows_regions: bool = true,
    region: ?vk.RectLayerKHR = null,
    /// Null when nothing gets lost.
    loss: ?Loss = null,
    /// Counting the calls that may report it: the ones where it happens, first and again.
    loss_at: u32 = never,
    loss_again_at: u32 = never,
    /// From the first one on, every call.
    loss_forever: bool = false,
    loss_calls: u32 = 0,
    is_lost: bool = false,
    devices_created: u32 = 0,
    has_unfit_device: bool = false,
    /// Of the counter of the GPU. Zero for one that has none.
    time_bits: u32 = 36,
    /// How many times somebody asked for the times of a frame.
    times_asked: u32 = 0,
    /// The only mode is the one in which `present` waits for the compositor.
    has_only_fifo: bool = false,
    /// As the one of NVIDIA in X11, which shows an image at once instead.
    has_no_mailbox: bool = false,
    /// The different colors that were under what was drawn.
    backgrounds: [4][4]f32 = undefined,
    backgrounds_count: u32 = 0,
    /// The size that a window of X11 has. In Wayland it has none.
    window_size: vk.Extent2D = .{ .width = std.math.maxInt(u32), .height = std.math.maxInt(u32) },
    /// Of a swapchain, whether its `present` waits, and whether it has one without an answer.
    waits: [objects_max]bool = @splat(false),
    is_unanswered: [objects_max]bool = @splat(false),
    /// How many times a real driver would have waited inside of `present`.
    waits_count: u32 = 0,
    /// Since the newest device exists.
    present_count: u32 = 0,
    /// The same: how many different images got something from a buffer.
    copied_count: u32 = 0,
    /// Of any time that it was asked for.
    query_pools_count: u32 = 0,

    fn may_fail(name: []const u8) vk.Result {
        if (fails(name)) return .error_out_of_host_memory;
        const loss = driver.loss orelse return .success;
        if (!loss.may_come_from(name)) return .success;
        const call = driver.loss_calls;
        driver.loss_calls += 1;
        const is_chosen = call == driver.loss_at or call == driver.loss_again_at or
            (driver.loss_forever and call > driver.loss_at);
        if (is_chosen) {
            calls.lost = name;
            calls.lost_while_closing = calls.closing;
            calls.lost_while_starting = !calls.running;
            driver.is_lost = true;
        }
        if (!driver.is_lost) return .success;
        // A new device does not care about the fate of the old one.
        if (!is_chosen and std.mem.eql(u8, name, "vkCreateDevice")) return .success;
        return switch (loss) {
            .device => .error_device_lost,
            .surface => .error_surface_lost_khr,
        };
    }

    fn may_be_outdated(name: []const u8) vk.Result {
        const call = driver.window_calls;
        driver.window_calls += 1;
        if (driver.outdated_at == call) return .error_out_of_date_khr;
        return may_fail(name);
    }

    fn create(comptime Handle: type, owner: u32) Handle {
        const number = if (Handle == vk.ImageView) place_of_view() else new_place();
        driver.alive[number] = true;
        driver.owners[number] = owner;
        if (Handle == vk.Device) {
            driver.devices_created += 1;
            driver.present_count = 0;
            driver.copied_count = 0;
        }
        if (Handle == vk.Device and driver.loss == .device) driver.is_lost = false;
        if (Handle == vk.SurfaceKHR and driver.loss == .surface) driver.is_lost = false;
        return to_handle(Handle, number);
    }

    fn new_place() u32 {
        defer driver.created += 1;
        return driver.created;
    }

    fn place_of_view() u32 {
        for (driver.is_view, driver.alive, 0..) |is_view, is_alive, number| {
            if (is_view and !is_alive) return @intCast(number);
        }
        const number = new_place();
        driver.is_view[number] = true;
        return number;
    }

    fn destroy(handle: anytype, name: []const u8) void {
        const number = to_number(handle);
        if (number == 0) return;
        if (!driver.alive[number]) blame(name);
        driver.alive[number] = false;
        for (driver.alive, driver.owners) |alive, owner| {
            if (alive and owner == number) blame(name);
        }
    }

    fn note_background(self: *Driver, color: [4]f32) void {
        for (self.backgrounds[0..self.backgrounds_count]) |other| {
            if (std.mem.eql(f32, &other, &color)) return;
        }
        if (self.backgrounds_count == self.backgrounds.len) return;
        self.backgrounds[self.backgrounds_count] = color;
        self.backgrounds_count += 1;
    }

    /// A surface has one swapchain, and another one only takes its place when it says so.
    fn give_up(old: vk.SwapchainKHR, surface: vk.SurfaceKHR, name: []const u8) void {
        driver.is_retired[to_number(old)] = true;
        for (driver.surface_of, driver.alive, driver.is_retired) |other, is_alive, is_retired| {
            if (other == to_number(surface) and is_alive and !is_retired) blame(name);
        }
    }

    /// A fence is used once, and then it is only right after `vkResetFences`.
    fn use_fence(fence: vk.Fence, name: []const u8) void {
        check_alive(fence, name);
        if (driver.is_used[to_number(fence)]) blame(name);
        driver.is_used[to_number(fence)] = true;
    }

    /// The null handle is not alive either.
    fn check_alive(handle: anytype, name: []const u8) void {
        if (!driver.alive[owner_number(handle)]) blame(name);
    }

    /// For what is not created but obtained, such as a queue. It exists for as long as its owner.
    fn part_of(comptime Handle: type, owner: anytype) Handle {
        return to_handle(Handle, objects_max + to_number(owner));
    }

    /// The first place whose swapchain is gone.
    fn new_image(swapchain: vk.SwapchainKHR) vk.Image {
        for (&driver.images, 0..) |*image, place| {
            if (driver.alive[image.swapchain]) continue;
            driver.images_count += 1;
            image.* = .{ .swapchain = to_number(swapchain), .age = driver.images_count };
            return to_handle(vk.Image, @intCast(images_first + place));
        }
        @panic("more images than the fake driver has");
    }

    fn new_commands(pool: vk.CommandPool) vk.CommandBuffer {
        const place = driver.commands_count;
        driver.commands_count += 1;
        driver.commands[place] = .{ .pool = to_number(pool) };
        return to_handle(vk.CommandBuffer, commands_first + place);
    }

    /// These commands were just recorded for that image.
    fn note_drawn(command: vk.CommandBuffer, image: u32) void {
        const commands = &driver.commands[to_number(command) - commands_first];
        commands.place = image - images_first;
        commands.age = driver.images[commands.place].age;
    }

    /// Commands for an image that is gone draw on another one, or on nothing.
    fn check_drawn(command: vk.CommandBuffer, name: []const u8) void {
        const commands = driver.commands[to_number(command) - commands_first];
        if (commands.age == 0) return;
        const image = driver.images[commands.place];
        if (image.age != commands.age or !driver.alive[image.swapchain]) blame(name);
    }

    pub fn alive_count() u32 {
        var count: u32 = 0;
        for (driver.alive) |alive| count += @intFromBool(alive);
        return count;
    }
};

/// Vulkan functions have no context of their own, so there is one driver at a time.
pub var driver: Driver = .{};
var memory: [memory_bytes]u8 align(64) = undefined;

fn to_handle(comptime Handle: type, number: u32) Handle {
    return switch (@typeInfo(Handle)) {
        .pointer => @ptrFromInt(@as(usize, number) * 16),
        else => @fromBackingInt(@intCast(number)),
    };
}

fn to_number(handle: anytype) u32 {
    return switch (@typeInfo(@TypeOf(handle))) {
        .pointer => @intCast(@intFromPtr(handle) / 16),
        else => @intCast(@backingInt(handle)),
    };
}

pub fn loader(
    _: ?vk.Instance,
    name: [*:0]const u8,
) callconv(vk.vulkan_call_conv) vk.PfnVoidFunction {
    return find(std.mem.span(name));
}

fn device_loader(
    _: vk.Device,
    name: [*:0]const u8,
) callconv(vk.vulkan_call_conv) vk.PfnVoidFunction {
    return find(std.mem.span(name));
}

const Entry = struct { []const u8, *const fn () callconv(vk.vulkan_call_conv) void };

/// What is not here is null, and calling it stops the test.
const table = [_]Entry{
    .{ "vkGetDeviceProcAddr", @ptrCast(&device_loader) },
    .{ "vkEnumeratePhysicalDevices", @ptrCast(&enumerate_physical_devices) },
    .{ "vkEnumerateDeviceExtensionProperties", @ptrCast(&enumerate_extensions) },
    .{ "vkGetPhysicalDeviceProperties", @ptrCast(&get_properties) },
    .{ "vkGetPhysicalDeviceFeatures2", @ptrCast(&get_features) },
    .{ "vkGetPhysicalDeviceMemoryProperties", @ptrCast(&get_memory_properties) },
    .{ "vkGetPhysicalDeviceQueueFamilyProperties", @ptrCast(&get_families) },
    .{ "vkGetDeviceQueue", @ptrCast(&get_queue) },
    .{ "vkGetBufferMemoryRequirements", @ptrCast(&get_buffer_requirements) },
    .{ "vkGetImageMemoryRequirements", @ptrCast(&get_image_requirements) },
    .{ "vkMapMemory", @ptrCast(&map_memory) },
    .{ "vkAllocateCommandBuffers", @ptrCast(&allocate_commands) },
    .{ "vkAllocateDescriptorSets", @ptrCast(&allocate_sets) },
    .{ "vkUpdateDescriptorSets", @ptrCast(&update_sets) },
    .{ "vkCmdBindDescriptorSets", @ptrCast(&bind_sets) },
    .{ "vkCmdCopyBufferToImage", @ptrCast(&copy_to_image) },
    .{ "vkCreateGraphicsPipelines", @ptrCast(&create_pipelines) },
    .{ "vkCreateInstance", @ptrCast(&create_instance) },
    .{ "vkDestroyInstance", @ptrCast(&DestroyOwner(vk.Instance, "vkDestroyInstance").call) },
    .{ "vkDestroyDevice", @ptrCast(&DestroyOwner(vk.Device, "vkDestroyDevice").call) },
    .{ "vkDestroySurfaceKHR", @ptrCast(&destroy_surface) },
    .{ "vkGetPhysicalDeviceWaylandPresentationSupportKHR", @ptrCast(&get_support) },
    .{ "vkGetPhysicalDeviceSurfaceCapabilitiesKHR", @ptrCast(&get_capabilities) },
    .{ "vkGetPhysicalDeviceSurfaceFormatsKHR", @ptrCast(&get_formats) },
    .{ "vkGetPhysicalDeviceSurfacePresentModesKHR", @ptrCast(&get_present_modes) },
    .{ "vkGetSwapchainImagesKHR", @ptrCast(&get_images) },
    .{ "vkAcquireNextImageKHR", @ptrCast(&acquire) },
    .{ "vkQueuePresentKHR", @ptrCast(&present) },
    creates("vkCreateWaylandSurfaceKHR", vk.PfnCreateWaylandSurfaceKHR),
    creates("vkCreateXcbSurfaceKHR", vk.PfnCreateXcbSurfaceKHR),
    .{ "vkGetPhysicalDeviceXcbPresentationSupportKHR", @ptrCast(&get_x11_support) },
    creates("vkCreateSwapchainKHR", vk.PfnCreateSwapchainKHR),
    creates("vkCreateSemaphore", vk.PfnCreateSemaphore),
    destroys("vkDestroySwapchainKHR", vk.SwapchainKHR),
    destroys("vkDestroySemaphore", vk.Semaphore),
    does_nothing("vkDeviceWaitIdle", vk.PfnDeviceWaitIdle),
    .{ "vkGetFenceStatus", @ptrCast(&fence_status) },
    creates("vkCreateDevice", vk.PfnCreateDevice),
    creates("vkAllocateMemory", vk.PfnAllocateMemory),
    creates("vkCreateBuffer", vk.PfnCreateBuffer),
    creates("vkCreateCommandPool", vk.PfnCreateCommandPool),
    creates("vkCreateDescriptorPool", vk.PfnCreateDescriptorPool),
    creates("vkCreateDescriptorSetLayout", vk.PfnCreateDescriptorSetLayout),
    creates("vkCreateFence", vk.PfnCreateFence),
    creates("vkCreateImage", vk.PfnCreateImage),
    creates("vkCreateImageView", vk.PfnCreateImageView),
    creates("vkCreatePipelineLayout", vk.PfnCreatePipelineLayout),
    creates("vkCreateQueryPool", vk.PfnCreateQueryPool),
    creates("vkCreateShaderModule", vk.PfnCreateShaderModule),
    destroys("vkFreeMemory", vk.DeviceMemory),
    destroys("vkDestroyBuffer", vk.Buffer),
    destroys("vkDestroyCommandPool", vk.CommandPool),
    destroys("vkDestroyDescriptorPool", vk.DescriptorPool),
    destroys("vkDestroyDescriptorSetLayout", vk.DescriptorSetLayout),
    destroys("vkDestroyFence", vk.Fence),
    destroys("vkDestroyImage", vk.Image),
    destroys("vkDestroyImageView", vk.ImageView),
    destroys("vkDestroyPipeline", vk.Pipeline),
    destroys("vkDestroyPipelineLayout", vk.PipelineLayout),
    destroys("vkDestroyQueryPool", vk.QueryPool),
    destroys("vkDestroyShaderModule", vk.ShaderModule),
    does_nothing("vkBindBufferMemory", vk.PfnBindBufferMemory),
    does_nothing("vkBindImageMemory", vk.PfnBindImageMemory),
    does_nothing("vkBeginCommandBuffer", vk.PfnBeginCommandBuffer),
    does_nothing("vkEndCommandBuffer", vk.PfnEndCommandBuffer),
    .{ "vkQueueSubmit2", @ptrCast(&submit) },
    .{ "vkWaitForFences", @ptrCast(&wait_for_fences) },
    .{ "vkResetFences", @ptrCast(&reset_fences) },
    .{ "vkGetQueryPoolResults", @ptrCast(&get_times) },
    does_nothing("vkCmdResetQueryPool", vk.PfnCmdResetQueryPool),
    does_nothing("vkCmdWriteTimestamp2", vk.PfnCmdWriteTimestamp2),
    .{ "vkCmdPipelineBarrier2", @ptrCast(&change_images) },
    .{ "vkCmdBeginRendering", @ptrCast(&begin_rendering) },
    does_nothing("vkCmdEndRendering", vk.PfnCmdEndRendering),
    does_nothing("vkCmdSetViewport", vk.PfnCmdSetViewport),
    does_nothing("vkCmdSetScissor", vk.PfnCmdSetScissor),
    does_nothing("vkCmdPushConstants", vk.PfnCmdPushConstants),
    .{ "vkCmdBindVertexBuffers", @ptrCast(&bind_buffers) },
    does_nothing("vkCmdBindPipeline", vk.PfnCmdBindPipeline),
    does_nothing("vkCmdDrawIndirect", vk.PfnCmdDrawIndirect),
    .{ "vkCmdCopyImageToBuffer", @ptrCast(&copy_image_to_buffer) },
};

fn find(name: []const u8) vk.PfnVoidFunction {
    for (table) |entry| if (std.mem.eql(u8, entry[0], name)) return entry[1];
    return null;
}

fn Parameter(comptime Function: type, comptime index: u32) type {
    return @typeInfo(@typeInfo(Function).pointer.child).@"fn".param_types[index].?;
}

fn creates(comptime name: []const u8, comptime Function: type) Entry {
    const Owner = Parameter(Function, 0);
    const Handle = @typeInfo(Parameter(Function, 3)).pointer.child;
    const thunk = struct {
        fn call(
            owner: Owner,
            info: Parameter(Function, 1),
            _: ?*const vk.AllocationCallbacks,
            out: *Handle,
        ) callconv(vk.vulkan_call_conv) vk.Result {
            Driver.check_alive(owner, name);
            if (Handle == vk.SwapchainKHR) {
                Driver.check_alive(info.surface, name);
                const extent = info.image_extent;
                if (extent.width == 0 or extent.width > image_side_max) blame(name);
                if (extent.height == 0 or extent.height > image_side_max) blame(name);
                // What a window of X11 shows has its size.
                const wanted = driver.window_size;
                const is_free = wanted.width == std.math.maxInt(u32);
                if (!is_free and !std.meta.eql(wanted, extent)) blame(name);
                if (info.old_swapchain != .null) Driver.check_alive(info.old_swapchain, name);
                Driver.give_up(info.old_swapchain, info.surface, name);
            }
            const result = Driver.may_fail(name);
            if (result != .success) return result;
            if (Handle == vk.DeviceMemory) {
                const is_first = info.memory_type_index == 0;
                if (is_first and driver.first_memory_is_full) return .error_out_of_device_memory;
            }
            out.* = Driver.create(Handle, owner_number(owner));
            if (Handle == vk.QueryPool) driver.query_pools_count += 1;
            if (Handle == vk.SurfaceKHR) {
                const has_number = @hasField(@TypeOf(info.*), "window");
                const surface = &driver.surfaces[to_number(out.*)];
                surface.* = if (has_number) @ptrFromInt(info.window) else info.surface;
            }
            const size = &driver.sizes[to_number(out.*)];
            if (Handle == vk.Image) size.* = info.extent.width;
            if (Handle == vk.SwapchainKHR) {
                driver.extents[to_number(out.*)] = info.image_extent;
                driver.surface_of[to_number(out.*)] = to_number(info.surface);
                driver.surfaces[to_number(out.*)] = driver.surfaces[to_number(info.surface)];
                driver.waits[to_number(out.*)] = info.present_mode == .fifo_khr;
                driver.is_unanswered[to_number(out.*)] = false;
            }
            if (Handle == vk.Buffer) size.* = @intCast(info.size);
            return result;
        }
    };
    return .{ name, @ptrCast(&thunk.call) };
}

fn destroys(comptime name: []const u8, comptime Handle: type) Entry {
    const thunk = struct {
        fn call(
            owner: vk.Device,
            handle: Handle,
            _: ?*const vk.AllocationCallbacks,
        ) callconv(vk.vulkan_call_conv) void {
            Driver.check_alive(owner, name);
            Driver.destroy(handle, name);
        }
    };
    return .{ name, @ptrCast(&thunk.call) };
}

fn DestroyOwner(comptime Handle: type, comptime name: []const u8) type {
    return struct {
        fn call(
            handle: ?Handle,
            _: ?*const vk.AllocationCallbacks,
        ) callconv(vk.vulkan_call_conv) void {
            if (handle) |value| Driver.destroy(value, name);
        }
    };
}

/// The object that this one ends with, or itself. The instance is the owner of what a physical
/// device creates.
fn owner_number(owner: anytype) u32 {
    const number = to_number(owner);
    if (number >= commands_first and number < commands_first + commands_max) {
        return driver.commands[number - commands_first].pool;
    }
    if (number >= images_first and number < commands_first) {
        return driver.images[number - images_first].swapchain;
    }
    return if (number > objects_max) number - objects_max else number;
}

fn check_handles(values: anytype, name: []const u8) void {
    inline for (values) |value| switch (@TypeOf(value)) {
        vk.Device,
        vk.Queue,
        vk.CommandBuffer,
        vk.Buffer,
        vk.DeviceMemory,
        vk.Fence,
        vk.Image,
        vk.Pipeline,
        vk.PipelineLayout,
        vk.QueryPool,
        => Driver.check_alive(value, name),
        else => {},
    };
}

/// What it gets has to exist. Apart from that only its result matters, if it has one.
fn does_nothing(comptime name: []const u8, comptime Function: type) Entry {
    const info = @typeInfo(@typeInfo(Function).pointer.child).@"fn";
    const Result = info.return_type.?;
    const P = info.param_types;
    const cc = vk.vulkan_call_conv;
    const thunk = struct {
        fn answer(values: anytype) Result {
            check_handles(values, name);
            return if (Result == void) {} else Driver.may_fail(name);
        }
        fn one(a: P[0].?) callconv(cc) Result {
            return answer(.{a});
        }
        fn two(a: P[0].?, b: P[1].?) callconv(cc) Result {
            return answer(.{ a, b });
        }
        fn three(a: P[0].?, b: P[1].?, c: P[2].?) callconv(cc) Result {
            return answer(.{ a, b, c });
        }
        fn four(a: P[0].?, b: P[1].?, c: P[2].?, _: P[3].?) callconv(cc) Result {
            return answer(.{ a, b, c });
        }
        fn five(a: P[0].?, b: P[1].?, c: P[2].?, _: P[3].?, _: P[4].?) callconv(cc) Result {
            return answer(.{ a, b, c });
        }
        fn six(
            a: P[0].?,
            b: P[1].?,
            _: P[2].?,
            d: P[3].?,
            _: P[4].?,
            _: P[5].?,
        ) callconv(cc) Result {
            return answer(.{ a, b, d });
        }
        fn eight(
            a: P[0].?,
            b: P[1].?,
            _: P[2].?,
            _: P[3].?,
            _: P[4].?,
            _: P[5].?,
            _: P[6].?,
            _: P[7].?,
        ) callconv(cc) Result {
            return answer(.{ a, b });
        }
    };
    return .{ name, switch (P.len) {
        1 => @ptrCast(&thunk.one),
        2 => @ptrCast(&thunk.two),
        3 => @ptrCast(&thunk.three),
        4 => @ptrCast(&thunk.four),
        5 => @ptrCast(&thunk.five),
        6 => @ptrCast(&thunk.six),
        8 => @ptrCast(&thunk.eight),
        else => @compileError(name),
    } };
}

fn create_instance(
    _: *const vk.InstanceCreateInfo,
    _: ?*const vk.AllocationCallbacks,
    out: *vk.Instance,
) callconv(vk.vulkan_call_conv) vk.Result {
    const result = Driver.may_fail("vkCreateInstance");
    if (result == .success) out.* = Driver.create(vk.Instance, 0);
    return result;
}

fn create_pipelines(
    device: vk.Device,
    _: vk.PipelineCache,
    _: u32,
    _: [*]const vk.GraphicsPipelineCreateInfo,
    _: ?*const vk.AllocationCallbacks,
    out: [*]vk.Pipeline,
) callconv(vk.vulkan_call_conv) vk.Result {
    Driver.check_alive(device, "vkCreateGraphicsPipelines");
    const result = Driver.may_fail("vkCreateGraphicsPipelines");
    if (result == .success) out[0] = Driver.create(vk.Pipeline, to_number(device));
    return result;
}

/// Not counted as objects: their pool owns them.
fn allocate_commands(
    _: vk.Device,
    info: *const vk.CommandBufferAllocateInfo,
    out: [*]vk.CommandBuffer,
) callconv(vk.vulkan_call_conv) vk.Result {
    Driver.check_alive(info.command_pool, "vkAllocateCommandBuffers");
    const result = Driver.may_fail("vkAllocateCommandBuffers");
    if (result != .success) return result;
    for (out[0..info.command_buffer_count]) |*command| {
        command.* = Driver.new_commands(info.command_pool);
    }
    return result;
}

/// Like the command buffers, they belong to their pool.
fn allocate_sets(
    _: vk.Device,
    info: *const vk.DescriptorSetAllocateInfo,
    out: [*]vk.DescriptorSet,
) callconv(vk.vulkan_call_conv) vk.Result {
    const name = "vkAllocateDescriptorSets";
    Driver.check_alive(info.descriptor_pool, name);
    for (info.p_set_layouts[0..info.descriptor_set_count]) |layout| {
        Driver.check_alive(layout, name);
    }
    const result = Driver.may_fail(name);
    if (result == .success) out[0] = Driver.part_of(vk.DescriptorSet, info.descriptor_pool);
    return result;
}

fn update_sets(
    _: vk.Device,
    count: u32,
    writes: ?[*]const vk.WriteDescriptorSet,
    _: u32,
    _: ?[*]const vk.CopyDescriptorSet,
) callconv(vk.vulkan_call_conv) void {
    for (writes.?[0..count]) |write| {
        Driver.check_alive(write.dst_set, "vkUpdateDescriptorSets");
        Driver.check_alive(write.p_image_info.?[0].image_view, "vkUpdateDescriptorSets");
    }
}

fn bind_sets(
    command: vk.CommandBuffer,
    _: vk.PipelineBindPoint,
    layout: vk.PipelineLayout,
    _: u32,
    count: u32,
    sets: [*]const vk.DescriptorSet,
    _: u32,
    _: ?[*]const u32,
) callconv(vk.vulkan_call_conv) void {
    Driver.check_alive(command, "vkCmdBindDescriptorSets");
    Driver.check_alive(layout, "vkCmdBindDescriptorSets");
    for (sets[0..count]) |set| Driver.check_alive(set, "vkCmdBindDescriptorSets");
}

/// Every region has to lie inside the buffer and inside the image. Both atlases are square.
fn copy_to_image(
    command: vk.CommandBuffer,
    buffer: vk.Buffer,
    image: vk.Image,
    _: vk.ImageLayout,
    count: u32,
    regions: [*]const vk.BufferImageCopy,
) callconv(vk.vulkan_call_conv) void {
    const name = "vkCmdCopyBufferToImage";
    Driver.check_alive(command, name);
    Driver.check_alive(buffer, name);
    Driver.check_alive(image, name);
    const side = driver.sizes[to_number(image)];
    for (regions[0..count]) |region| {
        const extent = region.image_extent;
        if (extent.width == 0 or extent.height == 0) blame(name);
        if (@as(u32, @intCast(region.image_offset.x)) + extent.width > side) blame(name);
        if (@as(u32, @intCast(region.image_offset.y)) + extent.height > side) blame(name);
        const bytes = extent.width * extent.height;
        if (region.buffer_offset + bytes > driver.sizes[to_number(buffer)]) blame(name);
    }
    const copied = &driver.copied[to_number(image)];
    if (!copied.*) driver.copied_count += 1;
    copied.* = true;
}

fn begin_rendering(
    command: vk.CommandBuffer,
    info: *const vk.RenderingInfo,
) callconv(vk.vulkan_call_conv) void {
    Driver.check_alive(command, "vkCmdBeginRendering");
    driver.note_background(info.p_color_attachments.?[0].clear_value.color.float_32);
}

/// An atlas that changes from an unknown layout may lose every glyph it has. Real drivers often
/// keep them, so no picture would show it.
fn change_images(
    command: vk.CommandBuffer,
    info: *const vk.DependencyInfo,
) callconv(vk.vulkan_call_conv) void {
    const name = "vkCmdPipelineBarrier2";
    Driver.check_alive(command, name);
    const count = info.image_memory_barrier_count;
    if (count == 0) return;
    for (info.p_image_memory_barriers.?[0..count]) |barrier| {
        Driver.check_alive(barrier.image, name);
        const number = to_number(barrier.image);
        // The image of a swapchain is drawn again from nothing.
        if (number >= images_first) {
            Driver.note_drawn(command, number);
            continue;
        }
        if (barrier.old_layout == .undefined and driver.copied[number]) blame(name);
    }
}

/// Every pixel of every image is this one, in the order of its format.
pub const pixel: [4]u8 = .{ 10, 20, 30, 40 };

fn copy_image_to_buffer(
    _: vk.CommandBuffer,
    _: vk.Image,
    _: vk.ImageLayout,
    _: vk.Buffer,
    count: u32,
    regions: ?[*]const vk.BufferImageCopy,
) callconv(vk.vulkan_call_conv) void {
    for (regions.?[0..count]) |region| {
        const extent = region.image_extent;
        const bytes = memory[0..@min(memory.len, extent.width * extent.height * pixel.len)];
        for (bytes, 0..) |*byte, index| byte.* = pixel[index % pixel.len];
    }
}

fn map_memory(
    _: vk.Device,
    handle: vk.DeviceMemory,
    _: vk.DeviceSize,
    _: vk.DeviceSize,
    _: vk.MemoryMapFlags,
    out: *?*anyopaque,
) callconv(vk.vulkan_call_conv) vk.Result {
    Driver.check_alive(handle, "vkMapMemory");
    out.* = &memory;
    return Driver.may_fail("vkMapMemory");
}

fn enumerate_physical_devices(
    instance: vk.Instance,
    count: *u32,
    out: ?[*]vk.PhysicalDevice,
) callconv(vk.vulkan_call_conv) vk.Result {
    count.* = 1;
    out.?[0] = Driver.part_of(vk.PhysicalDevice, instance);
    if (driver.has_unfit_device) {
        out.?[1] = out.?[0];
        out.?[0] = unfit_device;
        count.* = 2;
    }
    return Driver.may_fail("vkEnumeratePhysicalDevices");
}

/// The others are known to be there.
fn enumerate_extensions(
    _: vk.PhysicalDevice,
    _: ?[*:0]const u8,
    count: *u32,
    out: ?[*]vk.ExtensionProperties,
) callconv(vk.vulkan_call_conv) vk.Result {
    count.* = @intFromBool(driver.knows_regions);
    if (driver.knows_regions) {
        const name = vk.device_extensions.khr_incremental_present.name;
        out.?[0] = .{ .extension_name = @splat(0), .spec_version = 1 };
        @memcpy(out.?[0].extension_name[0..name.len], name);
    }
    return Driver.may_fail("vkEnumerateDeviceExtensionProperties");
}

/// The first one of two, faster than the other, which cannot show windows.
const unfit_device = to_handle(vk.PhysicalDevice, 3 * objects_max);

fn get_features(
    physical: vk.PhysicalDevice,
    out: *vk.PhysicalDeviceFeatures2,
) callconv(vk.vulkan_call_conv) void {
    out.features.dual_src_blend = .true;
    // Asked without it, it is only about the ones that every device knows.
    const next = out.p_next orelse return;
    const maintenance: *vk.PhysicalDeviceSwapchainMaintenance1FeaturesEXT =
        @ptrCast(@alignCast(next));
    if (physical != unfit_device) maintenance.swapchain_maintenance_1 = .true;
}

fn get_properties(
    physical: vk.PhysicalDevice,
    out: *vk.PhysicalDeviceProperties,
) callconv(vk.vulkan_call_conv) void {
    out.* = std.mem.zeroes(vk.PhysicalDeviceProperties);
    out.api_version = vk.API_VERSION_1_3.toU32();
    out.device_type = if (physical == unfit_device) .discrete_gpu else .cpu;
    out.limits.timestamp_compute_and_graphics = .true;
    out.limits.timestamp_period = 1;
    out.limits.max_image_dimension_2d = image_side_max;
}

fn get_memory_properties(
    _: vk.PhysicalDevice,
    out: *vk.PhysicalDeviceMemoryProperties,
) callconv(vk.vulkan_call_conv) void {
    out.* = std.mem.zeroes(vk.PhysicalDeviceMemoryProperties);
    out.memory_type_count = 2;
    out.memory_types[0].property_flags = .{
        .device_local = true,
        .host_visible = true,
        .host_coherent = true,
    };
    out.memory_types[1].property_flags = .{ .host_visible = true, .host_coherent = true };
}

fn get_families(
    _: vk.PhysicalDevice,
    count: *u32,
    out: ?[*]vk.QueueFamilyProperties,
) callconv(vk.vulkan_call_conv) void {
    count.* = 1;
    out.?[0] = std.mem.zeroes(vk.QueueFamilyProperties);
    out.?[0].queue_flags = .{ .graphics = true };
    out.?[0].timestamp_valid_bits = driver.time_bits;
}

/// The counter starts again inside of each frame, and what is above its bits means nothing.
fn get_times(
    device: vk.Device,
    pool: vk.QueryPool,
    _: u32,
    count: u32,
    size: usize,
    out: *anyopaque,
    _: vk.DeviceSize,
    _: vk.QueryResultFlags,
) callconv(vk.vulkan_call_conv) vk.Result {
    const name = "vkGetQueryPoolResults";
    Driver.check_alive(device, name);
    Driver.check_alive(pool, name);
    driver.times_asked += 1;
    const ticks: *[2]u64 = @ptrCast(@alignCast(out));
    if (count != ticks.len or size != @sizeOf([2]u64)) blame(name);
    const bits: u6 = @intCast(driver.time_bits);
    const above = @as(u64, 5) << bits;
    ticks.* = .{ above | ((@as(u64, 1) << bits) - 400), frame_ns - 400 };
    return Driver.may_fail(name);
}

fn get_queue(
    device: vk.Device,
    _: u32,
    _: u32,
    out: *vk.Queue,
) callconv(vk.vulkan_call_conv) void {
    out.* = Driver.part_of(vk.Queue, device);
}

fn get_buffer_requirements(
    _: vk.Device,
    _: vk.Buffer,
    out: *vk.MemoryRequirements,
) callconv(vk.vulkan_call_conv) void {
    out.* = .{ .size = 4096, .alignment = 64, .memory_type_bits = 3 };
}

fn get_image_requirements(
    _: vk.Device,
    _: vk.Image,
    out: *vk.MemoryRequirements,
) callconv(vk.vulkan_call_conv) void {
    out.* = .{ .size = 4096, .alignment = 64, .memory_type_bits = 3 };
}

fn destroy_surface(
    _: vk.Instance,
    handle: vk.SurfaceKHR,
    _: ?*const vk.AllocationCallbacks,
) callconv(vk.vulkan_call_conv) void {
    Driver.destroy(handle, "vkDestroySurfaceKHR");
}

fn get_support(
    _: vk.PhysicalDevice,
    _: u32,
    _: *vk.wl_display,
) callconv(vk.vulkan_call_conv) vk.Bool32 {
    return .true;
}

fn get_x11_support(
    _: vk.PhysicalDevice,
    _: u32,
    _: *vk.xcb_connection_t,
    _: vk.xcb_visualid_t,
) callconv(vk.vulkan_call_conv) vk.Bool32 {
    return .true;
}

fn get_capabilities(
    _: vk.PhysicalDevice,
    surface: vk.SurfaceKHR,
    out: *vk.SurfaceCapabilitiesKHR,
) callconv(vk.vulkan_call_conv) vk.Result {
    Driver.check_alive(surface, "vkGetPhysicalDeviceSurfaceCapabilitiesKHR");
    out.* = std.mem.zeroes(vk.SurfaceCapabilitiesKHR);
    out.min_image_count = swapchain_images;
    out.current_extent = driver.window_size;
    return Driver.may_fail("vkGetPhysicalDeviceSurfaceCapabilitiesKHR");
}

fn get_formats(
    _: vk.PhysicalDevice,
    _: vk.SurfaceKHR,
    count: *u32,
    out: ?[*]vk.SurfaceFormatKHR,
) callconv(vk.vulkan_call_conv) vk.Result {
    count.* = 2;
    out.?[0] = .{ .format = .b8g8r8a8_srgb, .color_space = .srgb_nonlinear_khr };
    out.?[1] = .{ .format = .b8g8r8a8_unorm, .color_space = .srgb_nonlinear_khr };
    return Driver.may_fail("vkGetPhysicalDeviceSurfaceFormatsKHR");
}

fn get_present_modes(
    _: vk.PhysicalDevice,
    surface: vk.SurfaceKHR,
    count: *u32,
    out: ?[*]vk.PresentModeKHR,
) callconv(vk.vulkan_call_conv) vk.Result {
    Driver.check_alive(surface, "vkGetPhysicalDeviceSurfacePresentModesKHR");
    count.* = if (driver.has_only_fifo) 1 else 2;
    out.?[0] = .fifo_khr;
    if (!driver.has_only_fifo) {
        out.?[1] = if (driver.has_no_mailbox) .immediate_khr else .mailbox_khr;
    }
    return Driver.may_fail("vkGetPhysicalDeviceSurfacePresentModesKHR");
}

/// Not counted as objects: their swapchain owns them.
fn get_images(
    _: vk.Device,
    swapchain: vk.SwapchainKHR,
    count: *u32,
    out: ?[*]vk.Image,
) callconv(vk.vulkan_call_conv) vk.Result {
    Driver.check_alive(swapchain, "vkGetSwapchainImagesKHR");
    count.* = swapchain_images;
    for (out.?[0..swapchain_images]) |*image| image.* = Driver.new_image(swapchain);
    return Driver.may_fail("vkGetSwapchainImagesKHR");
}

/// 1 ns was not enough for a real one, and 10 us were.
const hearing_ns = 10 * std.time.ns_per_us;

fn acquire(
    _: vk.Device,
    swapchain: vk.SwapchainKHR,
    wait_ns: u64,
    semaphore: vk.Semaphore,
    _: vk.Fence,
    out: *u32,
) callconv(vk.vulkan_call_conv) vk.Result {
    Driver.check_alive(swapchain, "vkAcquireNextImageKHR");
    Driver.check_alive(semaphore, "vkAcquireNextImageKHR");
    if (driver.window_calls >= driver.late_at and driver.late_count > 0) {
        // As the one of NVIDIA: it only hears that an image is free while it waits for one.
        if (wait_ns >= hearing_ns) driver.late_count -= 1;
        driver.late_waits_count += @intFromBool(wait_ns > std.time.ns_per_ms);
        return if (wait_ns > 0) .timeout else .not_ready;
    }
    // The same one each time, so that it comes back while its presentation has not ended.
    out.* = if (driver.presents_end_late) 0 else driver.window_calls % swapchain_images;
    if (driver.keeps_shown and driver.shown_image[to_number(swapchain)] == out.*) {
        out.* = (out.* + 1) % swapchain_images;
    }
    const result = Driver.may_be_outdated("vkAcquireNextImageKHR");
    if (result != .success) return result;
    // Only a presentation gives one back, and nobody would wait for the semaphore of the first.
    if (driver.is_taken[to_number(swapchain)]) blame("vkAcquireNextImageKHR");
    driver.is_taken[to_number(swapchain)] = true;
    return result;
}

fn present(
    queue: vk.Queue,
    info: *const vk.PresentInfoKHR,
) callconv(vk.vulkan_call_conv) vk.Result {
    const name = "vkQueuePresentKHR";
    Driver.check_alive(queue, name);
    Driver.check_alive(info.p_swapchains[0], name);
    Driver.check_alive(info.p_wait_semaphores.?[0], name);
    driver.is_taken[to_number(info.p_swapchains[0])] = false;
    driver.region = null;
    var next: *const vk.BaseInStructure = @ptrCast(@alignCast(info.p_next.?));
    if (next.s_type == .present_regions_khr) {
        const regions: *const vk.PresentRegionsKHR = @ptrCast(next);
        const region = &regions.p_regions.?[0];
        const box = region.p_rectangles.?[0];
        const whole = driver.extents[to_number(info.p_swapchains[0])];
        const right = @as(u32, @intCast(box.offset.x)) + box.extent.width;
        const bottom = @as(u32, @intCast(box.offset.y)) + box.extent.height;
        if (!driver.knows_regions or right > whole.width or bottom > whole.height) {
            blame(name);
        }
        driver.region = box;
        next = next.p_next.?;
    }
    const fences: *const vk.SwapchainPresentFenceInfoEXT = @ptrCast(@alignCast(next));
    Driver.use_fence(fences.p_fences[0], name);
    const result = Driver.may_be_outdated(name);
    if (result != .success) return result;
    driver.present_count += 1;
    driver.is_presenting[to_number(fences.p_fences[0])] = true;
    const swapchain = to_number(info.p_swapchains[0]);
    const surface = driver.surfaces[swapchain];
    for (&driver.shown_in) |*shown| if (shown.* == surface) {
        shown.* = null;
    };
    driver.shown_in[to_number(fences.p_fences[0])] = surface;
    driver.shown_image[swapchain] = info.p_image_indices[0];
    if (driver.waits[swapchain] and driver.is_unanswered[swapchain]) driver.waits_count += 1;
    driver.is_unanswered[swapchain] = true;
    const extent = driver.extents[swapchain];
    fake_wayland.show(driver.surfaces[swapchain], .{ extent.width, extent.height });
    return result;
}

fn submit(
    queue: vk.Queue,
    count: u32,
    list: ?[*]const vk.SubmitInfo2,
    fence: vk.Fence,
) callconv(vk.vulkan_call_conv) vk.Result {
    const name = "vkQueueSubmit2";
    Driver.check_alive(queue, name);
    Driver.use_fence(fence, name);
    for (list.?[0..count]) |info| {
        for (info.p_command_buffer_infos.?[0..info.command_buffer_info_count]) |commands| {
            Driver.check_alive(commands.command_buffer, name);
            Driver.check_drawn(commands.command_buffer, name);
        }
        for (0..info.wait_semaphore_info_count) |index| {
            Driver.check_alive(info.p_wait_semaphore_infos.?[index].semaphore, name);
        }
        for (0..info.signal_semaphore_info_count) |index| {
            Driver.check_alive(info.p_signal_semaphore_infos.?[index].semaphore, name);
        }
    }
    return Driver.may_fail(name);
}

fn fence_status(device: vk.Device, fence: vk.Fence) callconv(vk.vulkan_call_conv) vk.Result {
    Driver.check_alive(device, "vkGetFenceStatus");
    Driver.check_alive(fence, "vkGetFenceStatus");
    if (driver.presents_end_late and driver.is_presenting[to_number(fence)]) return .not_ready;
    if (driver.keeps_shown and driver.shown_in[to_number(fence)] != null) return .not_ready;
    return Driver.may_fail("vkGetFenceStatus");
}

fn wait_for_fences(
    device: vk.Device,
    count: u32,
    fences: [*]const vk.Fence,
    _: vk.Bool32,
    _: u64,
) callconv(vk.vulkan_call_conv) vk.Result {
    Driver.check_alive(device, "vkWaitForFences");
    for (fences[0..count]) |fence| {
        Driver.check_alive(fence, "vkWaitForFences");
        if (driver.keeps_shown and driver.shown_in[to_number(fence)] != null) return .timeout;
    }
    defer driver.stuck_calls += 1;
    if (driver.stuck_calls == driver.stuck_at) return .timeout;
    return Driver.may_fail("vkWaitForFences");
}

fn reset_fences(
    device: vk.Device,
    count: u32,
    fences: [*]const vk.Fence,
) callconv(vk.vulkan_call_conv) vk.Result {
    Driver.check_alive(device, "vkResetFences");
    for (fences[0..count]) |fence| {
        Driver.check_alive(fence, "vkResetFences");
        driver.is_presenting[to_number(fence)] = false;
        driver.is_used[to_number(fence)] = false;
    }
    return Driver.may_fail("vkResetFences");
}

fn bind_buffers(
    command: vk.CommandBuffer,
    _: u32,
    count: u32,
    buffers: ?[*]const vk.Buffer,
    _: ?[*]const vk.DeviceSize,
) callconv(vk.vulkan_call_conv) void {
    Driver.check_alive(command, "vkCmdBindVertexBuffers");
    for (buffers.?[0..count]) |buffer| Driver.check_alive(buffer, "vkCmdBindVertexBuffers");
}
