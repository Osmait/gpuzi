//! A Vulkan driver that draws nothing. It remembers every object that exists, so it can tell when
//! one is forgotten, destroyed twice or used after its end.

const std = @import("std");
const vk = @import("vulkan");
const blame = @import("calls.zig").blame;
const fails = @import("calls.zig").fails;
const fake_wayland = @import("fake_wayland.zig");

const objects_max = 1024;
const swapchain_images = 3;
const memory_bytes = 1 << 20;

pub const Driver = struct {
    alive: [objects_max]bool = @splat(false),
    /// Number 0 is the null handle.
    created: u32 = 1,
    /// Counting the calls that acquire and present: the one that finds that the window changed.
    outdated_at: ?u32 = null,
    window_calls: u32 = 0,

    fn may_fail(name: []const u8) vk.Result {
        return if (fails(name)) .error_out_of_host_memory else .success;
    }

    fn may_be_outdated(name: []const u8) vk.Result {
        const call = driver.window_calls;
        driver.window_calls += 1;
        if (driver.outdated_at == call) return .error_out_of_date_khr;
        return may_fail(name);
    }

    fn create(comptime Handle: type) Handle {
        const number = driver.created;
        driver.created += 1;
        driver.alive[number] = true;
        return to_handle(Handle, number);
    }

    fn destroy(handle: anytype, name: []const u8) void {
        const number = to_number(handle);
        if (number == 0) return;
        if (!driver.alive[number]) blame(name);
        driver.alive[number] = false;
    }

    fn check_alive(handle: anytype, name: []const u8) void {
        if (!driver.alive[to_number(handle)]) blame(name);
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
    .{ "vkGetPhysicalDeviceProperties", @ptrCast(&get_properties) },
    .{ "vkGetPhysicalDeviceMemoryProperties", @ptrCast(&get_memory_properties) },
    .{ "vkGetPhysicalDeviceQueueFamilyProperties", @ptrCast(&get_families) },
    .{ "vkGetDeviceQueue", @ptrCast(&get_queue) },
    .{ "vkGetBufferMemoryRequirements", @ptrCast(&get_buffer_requirements) },
    .{ "vkGetImageMemoryRequirements", @ptrCast(&get_image_requirements) },
    .{ "vkMapMemory", @ptrCast(&map_memory) },
    .{ "vkAllocateCommandBuffers", @ptrCast(&allocate_commands) },
    .{ "vkCreateGraphicsPipelines", @ptrCast(&create_pipelines) },
    .{ "vkCreateInstance", @ptrCast(&create_instance) },
    .{ "vkDestroyInstance", @ptrCast(&DestroyOwner(vk.Instance, "vkDestroyInstance").call) },
    .{ "vkDestroyDevice", @ptrCast(&DestroyOwner(vk.Device, "vkDestroyDevice").call) },
    .{ "vkDestroySurfaceKHR", @ptrCast(&destroy_surface) },
    .{ "vkGetPhysicalDeviceWaylandPresentationSupportKHR", @ptrCast(&get_support) },
    .{ "vkGetPhysicalDeviceSurfaceCapabilitiesKHR", @ptrCast(&get_capabilities) },
    .{ "vkGetPhysicalDeviceSurfaceFormatsKHR", @ptrCast(&get_formats) },
    .{ "vkGetSwapchainImagesKHR", @ptrCast(&get_images) },
    .{ "vkAcquireNextImageKHR", @ptrCast(&acquire) },
    .{ "vkQueuePresentKHR", @ptrCast(&present) },
    creates("vkCreateWaylandSurfaceKHR", vk.PfnCreateWaylandSurfaceKHR),
    creates("vkCreateSwapchainKHR", vk.PfnCreateSwapchainKHR),
    creates("vkCreateSemaphore", vk.PfnCreateSemaphore),
    destroys("vkDestroySwapchainKHR", vk.SwapchainKHR),
    destroys("vkDestroySemaphore", vk.Semaphore),
    does_nothing("vkDeviceWaitIdle", vk.PfnDeviceWaitIdle),
    does_nothing("vkGetFenceStatus", vk.PfnGetFenceStatus),
    creates("vkCreateDevice", vk.PfnCreateDevice),
    creates("vkAllocateMemory", vk.PfnAllocateMemory),
    creates("vkCreateBuffer", vk.PfnCreateBuffer),
    creates("vkCreateCommandPool", vk.PfnCreateCommandPool),
    creates("vkCreateFence", vk.PfnCreateFence),
    creates("vkCreateImage", vk.PfnCreateImage),
    creates("vkCreateImageView", vk.PfnCreateImageView),
    creates("vkCreatePipelineLayout", vk.PfnCreatePipelineLayout),
    creates("vkCreateQueryPool", vk.PfnCreateQueryPool),
    creates("vkCreateShaderModule", vk.PfnCreateShaderModule),
    destroys("vkFreeMemory", vk.DeviceMemory),
    destroys("vkDestroyBuffer", vk.Buffer),
    destroys("vkDestroyCommandPool", vk.CommandPool),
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
    does_nothing("vkQueueSubmit2", vk.PfnQueueSubmit2),
    does_nothing("vkWaitForFences", vk.PfnWaitForFences),
    does_nothing("vkResetFences", vk.PfnResetFences),
    does_nothing("vkGetQueryPoolResults", vk.PfnGetQueryPoolResults),
    does_nothing("vkCmdResetQueryPool", vk.PfnCmdResetQueryPool),
    does_nothing("vkCmdWriteTimestamp2", vk.PfnCmdWriteTimestamp2),
    does_nothing("vkCmdPipelineBarrier2", vk.PfnCmdPipelineBarrier2),
    does_nothing("vkCmdBeginRendering", vk.PfnCmdBeginRendering),
    does_nothing("vkCmdEndRendering", vk.PfnCmdEndRendering),
    does_nothing("vkCmdSetViewport", vk.PfnCmdSetViewport),
    does_nothing("vkCmdSetScissor", vk.PfnCmdSetScissor),
    does_nothing("vkCmdPushConstants", vk.PfnCmdPushConstants),
    does_nothing("vkCmdBindVertexBuffers", vk.PfnCmdBindVertexBuffers),
    does_nothing("vkCmdBindPipeline", vk.PfnCmdBindPipeline),
    does_nothing("vkCmdDraw", vk.PfnCmdDraw),
    does_nothing("vkCmdCopyImageToBuffer", vk.PfnCmdCopyImageToBuffer),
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
            _: Parameter(Function, 1),
            _: ?*const vk.AllocationCallbacks,
            out: *Handle,
        ) callconv(vk.vulkan_call_conv) vk.Result {
            if (Owner == vk.Device) Driver.check_alive(owner, name);
            const result = Driver.may_fail(name);
            if (result == .success) out.* = Driver.create(Handle);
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

/// Only its result matters, if it has one.
fn does_nothing(comptime name: []const u8, comptime Function: type) Entry {
    const info = @typeInfo(@typeInfo(Function).pointer.child).@"fn";
    const Result = info.return_type.?;
    const P = info.param_types;
    const cc = vk.vulkan_call_conv;
    const thunk = struct {
        fn answer() Result {
            return if (Result == void) {} else Driver.may_fail(name);
        }
        fn one(_: P[0].?) callconv(cc) Result {
            return answer();
        }
        fn two(_: P[0].?, _: P[1].?) callconv(cc) Result {
            return answer();
        }
        fn three(_: P[0].?, _: P[1].?, _: P[2].?) callconv(cc) Result {
            return answer();
        }
        fn four(_: P[0].?, _: P[1].?, _: P[2].?, _: P[3].?) callconv(cc) Result {
            return answer();
        }
        fn five(_: P[0].?, _: P[1].?, _: P[2].?, _: P[3].?, _: P[4].?) callconv(cc) Result {
            return answer();
        }
        fn six(
            _: P[0].?,
            _: P[1].?,
            _: P[2].?,
            _: P[3].?,
            _: P[4].?,
            _: P[5].?,
        ) callconv(cc) Result {
            return answer();
        }
        fn eight(
            _: P[0].?,
            _: P[1].?,
            _: P[2].?,
            _: P[3].?,
            _: P[4].?,
            _: P[5].?,
            _: P[6].?,
            _: P[7].?,
        ) callconv(cc) Result {
            return answer();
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
    if (result == .success) out.* = Driver.create(vk.Instance);
    return result;
}

fn create_pipelines(
    _: vk.Device,
    _: vk.PipelineCache,
    _: u32,
    _: [*]const vk.GraphicsPipelineCreateInfo,
    _: ?*const vk.AllocationCallbacks,
    out: [*]vk.Pipeline,
) callconv(vk.vulkan_call_conv) vk.Result {
    const result = Driver.may_fail("vkCreateGraphicsPipelines");
    if (result == .success) out[0] = Driver.create(vk.Pipeline);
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
    if (result == .success) out[0] = to_handle(vk.CommandBuffer, objects_max);
    return result;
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
    _: vk.Instance,
    count: *u32,
    out: ?[*]vk.PhysicalDevice,
) callconv(vk.vulkan_call_conv) vk.Result {
    count.* = 1;
    out.?[0] = to_handle(vk.PhysicalDevice, objects_max);
    return Driver.may_fail("vkEnumeratePhysicalDevices");
}

fn get_properties(
    _: vk.PhysicalDevice,
    out: *vk.PhysicalDeviceProperties,
) callconv(vk.vulkan_call_conv) void {
    out.* = std.mem.zeroes(vk.PhysicalDeviceProperties);
    out.api_version = vk.API_VERSION_1_3.toU32();
    out.device_type = .cpu;
    out.limits.timestamp_compute_and_graphics = .true;
    out.limits.timestamp_period = 1;
}

fn get_memory_properties(
    _: vk.PhysicalDevice,
    out: *vk.PhysicalDeviceMemoryProperties,
) callconv(vk.vulkan_call_conv) void {
    out.* = std.mem.zeroes(vk.PhysicalDeviceMemoryProperties);
    out.memory_type_count = 1;
    out.memory_types[0].property_flags = .{
        .device_local = true,
        .host_visible = true,
        .host_coherent = true,
    };
}

fn get_families(
    _: vk.PhysicalDevice,
    count: *u32,
    out: ?[*]vk.QueueFamilyProperties,
) callconv(vk.vulkan_call_conv) void {
    count.* = 1;
    out.?[0] = std.mem.zeroes(vk.QueueFamilyProperties);
    out.?[0].queue_flags = .{ .graphics = true };
}

fn get_queue(
    _: vk.Device,
    _: u32,
    _: u32,
    out: *vk.Queue,
) callconv(vk.vulkan_call_conv) void {
    out.* = to_handle(vk.Queue, objects_max);
}

fn get_buffer_requirements(
    _: vk.Device,
    _: vk.Buffer,
    out: *vk.MemoryRequirements,
) callconv(vk.vulkan_call_conv) void {
    out.* = .{ .size = 4096, .alignment = 64, .memory_type_bits = 1 };
}

fn get_image_requirements(
    _: vk.Device,
    _: vk.Image,
    out: *vk.MemoryRequirements,
) callconv(vk.vulkan_call_conv) void {
    out.* = .{ .size = 4096, .alignment = 64, .memory_type_bits = 1 };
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

fn get_capabilities(
    _: vk.PhysicalDevice,
    surface: vk.SurfaceKHR,
    out: *vk.SurfaceCapabilitiesKHR,
) callconv(vk.vulkan_call_conv) vk.Result {
    Driver.check_alive(surface, "vkGetPhysicalDeviceSurfaceCapabilitiesKHR");
    out.* = std.mem.zeroes(vk.SurfaceCapabilitiesKHR);
    out.min_image_count = swapchain_images;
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

/// Not counted as objects: their swapchain owns them.
fn get_images(
    _: vk.Device,
    swapchain: vk.SwapchainKHR,
    count: *u32,
    out: ?[*]vk.Image,
) callconv(vk.vulkan_call_conv) vk.Result {
    Driver.check_alive(swapchain, "vkGetSwapchainImagesKHR");
    count.* = swapchain_images;
    for (out.?[0..swapchain_images]) |*image| image.* = to_handle(vk.Image, objects_max);
    return Driver.may_fail("vkGetSwapchainImagesKHR");
}

fn acquire(
    _: vk.Device,
    swapchain: vk.SwapchainKHR,
    _: u64,
    semaphore: vk.Semaphore,
    _: vk.Fence,
    out: *u32,
) callconv(vk.vulkan_call_conv) vk.Result {
    Driver.check_alive(swapchain, "vkAcquireNextImageKHR");
    Driver.check_alive(semaphore, "vkAcquireNextImageKHR");
    out.* = driver.window_calls % swapchain_images;
    return Driver.may_be_outdated("vkAcquireNextImageKHR");
}

fn present(
    _: vk.Queue,
    info: *const vk.PresentInfoKHR,
) callconv(vk.vulkan_call_conv) vk.Result {
    Driver.check_alive(info.p_swapchains[0], "vkQueuePresentKHR");
    const result = Driver.may_be_outdated("vkQueuePresentKHR");
    if (result == .success) fake_wayland.commit();
    return result;
}
