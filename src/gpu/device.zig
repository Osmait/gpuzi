//! The connection to one GPU, and the few calls that everything else in this layer builds on.

const std = @import("std");
const vk = @import("vulkan");
const stdx = @import("stdx");
const system = @import("system.zig");
const LineMarker = @import("line_marker.zig").LineMarker;
const PipelineMaker = @import("pipeline_maker.zig").PipelineMaker;
const Size = @import("frame_schedule.zig").Size;
const assert = stdx.assert;

const devices_max = 16;
const families_max = 32;
const extensions_max = 2 + window_instance_extensions.len + 2;
const messages_printed_max = 5;

const validation_layer = "VK_LAYER_KHRONOS_validation";
/// Of a layer, or of all the drivers together.
const listed_extensions_max = 64;
/// The driver of NVIDIA has some 250.
const device_extensions_max = 512;
const yes: vk.Bool32 = .true;
/// Also look for commands that use the same memory without waiting for each other. Without the
/// second one, what a shader reads does not count.
const validation_settings = [_]vk.LayerSettingEXT{
    turned_on("validate_sync"),
    turned_on("syncval_shader_accesses_heuristic"),
};

fn turned_on(name: [*:0]const u8) vk.LayerSettingEXT {
    return .{
        .p_layer_name = validation_layer,
        .p_setting_name = name,
        .type = .bool32_ext,
        .value_count = 1,
        .p_values = &yes,
    };
}

/// How older layers are asked for the same. They always count what a shader reads.
const validation_features: vk.ValidationFeaturesEXT = .{
    .enabled_validation_feature_count = 1,
    .p_enabled_validation_features = &.{.synchronization_validation_ext},
};

/// `maintenance1` tells when the compositor is done with an image. Without it, one can only guess
/// when a swapchain may be destroyed.
const window_instance_extensions = [_][*:0]const u8{
    vk.instance_extensions.khr_surface.name,
    vk.instance_extensions.khr_get_surface_capabilities_2.name,
    vk.instance_extensions.ext_surface_maintenance_1.name,
};
const window_device_extensions = [_][*:0]const u8{
    vk.device_extensions.khr_swapchain.name,
    vk.device_extensions.ext_swapchain_maintenance_1.name,
};

/// `vkGetInstanceProcAddr`. A parameter, so that tests can give a driver that fails on demand.
pub const Loader = vk.PfnGetInstanceProcAddr;

pub const Device = struct {
    instance_wrapper: vk.InstanceWrapper,
    device_wrapper: vk.DeviceWrapper,
    instance: vk.InstanceProxy,
    handle: vk.DeviceProxy,
    messenger: vk.DebugUtilsMessengerEXT,
    physical: vk.PhysicalDevice,
    memory: vk.PhysicalDeviceMemoryProperties,
    queue: vk.Queue,
    family: u32,
    /// Null where the GPU cannot measure time.
    timestamp_period_ns: ?f32,
    /// How many bits its counter has.
    timestamp_bits: u32,
    name: [vk.MAX_PHYSICAL_DEVICE_NAME_SIZE]u8,
    /// Whether a shader may say how much of each color it covers, which `Smoothing.stripes` needs.
    mixes_each_color: bool = false,
    /// The longest side of an image.
    side_max: u32,
    /// Whether the desktop hears which part of a window changed, and leaves the rest as it was.
    tells_changes: bool = false,
    /// The layer that validates is from before `VK_EXT_layer_settings`, as the one of Ubuntu 24.04.
    /// It only counts what a shader reads when the same commands prepared it.
    validates_by_buffer: bool = false,
    /// What the validation layer complained about. It may speak from any thread.
    message_count: std.atomic.Value(u32),
    /// To open it again after losing it.
    options: Options,
    /// False when opening it again did not work. Then nothing else here means anything.
    is_open: bool,
    /// How many windows draw with it. Opening it again would leave the others with objects of the
    /// device that is gone, so then it is not done (ADR 0041).
    windows_count: u32 = 0,
    /// For the windows, one at a time. It is here because a device does not move.
    maker: PipelineMaker = .{},
    /// Whether the lines of a frame with many of them are worked out here (ADR 0161).
    marks_lines: bool = false,
    /// For all the windows. It has nothing until one of them asks.
    lines: LineMarker = .{},

    pub const Options = struct {
        loader: Loader,
        /// Needs the Khronos validation layer to be installed.
        validation: bool = false,
        prints_messages: bool = true,
        /// The `wl_display` of the windows, or the connection of libxcb. Without it, only offscreen
        /// drawing works.
        display: ?*anyopaque = null,
        /// In X11, how the screen shows colors. Null in Wayland.
        x11_visual: ?u32 = null,
        /// The windows want colors that are not of sRGB, if there is a way to tell the desktop.
        is_wide: bool = false,
        prefer: enum { fastest, software } = .fastest,
        /// Who may work out many lines at once, instead of the processor. One that shares its
        /// memory with the processor was never measured, and may be slower than it.
        lines: enum { own_memory, any, none } = .own_memory,
        /// Without them the calls to the driver come always in the same order, for tests.
        in_threads: bool = true,
    };

    const Family = struct { index: u32, timestamp_bits: u32 };
    const Choice = struct { physical: vk.PhysicalDevice, family: Family };

    /// In place, because the proxies point to the wrappers and the driver points to the counter.
    pub fn init(device: *Device, options: Options) !void {
        device.prepare(options);
        try device.open();
    }

    /// The part of `init` that calls nobody. Then `open` can be called from any thread.
    pub fn prepare(device: *Device, options: Options) void {
        device.message_count = .init(0);
        device.options = options;
        device.is_open = false;
        device.windows_count = 0;
        device.maker = .{};
        device.lines = .{};
    }

    /// What it can draw. Something larger is shown stretched or without its end, which is better
    /// than nothing.
    pub fn limited(device: *const Device, size: Size) Size {
        assert(device.is_open);
        return .{
            .width = @min(size.width, device.side_max),
            .height = @min(size.height, device.side_max),
        };
    }

    pub fn deinit(device: *Device) void {
        if (device.is_open) device.close();
    }

    /// A lost device cannot be repaired, only replaced. Everything created from it must be gone.
    /// The instance is replaced too, because the list of devices may have changed.
    pub fn reopen(device: *Device) !void {
        if (device.is_open) device.close();
        try device.open();
    }

    pub fn open(device: *Device) !void {
        assert(!device.is_open);
        try device.init_instance(device.options);
        errdefer device.deinit_instance();
        const choice = try device.choose(device.options.prefer);
        device.physical = choice.physical;
        device.family = choice.family.index;
        device.timestamp_bits = choice.family.timestamp_bits;
        device.memory = device.instance.getPhysicalDeviceMemoryProperties(device.physical);
        try device.init_handle();
        device.is_open = true;
    }

    fn close(device: *Device) void {
        assert(device.is_open);
        assert(device.maker.task == null);
        device.is_open = false;
        device.lines.deinit(device);
        device.handle.destroyDevice(null);
        device.deinit_instance();
    }

    fn init_instance(device: *Device, options: Options) !void {
        const base: vk.BaseWrapper = .load(options.loader);
        if (base.dispatch.vkCreateInstance == null) return error.VulkanMissing;
        const layers = [_][*:0]const u8{validation_layer};
        var extensions: [extensions_max][*:0]const u8 = undefined;
        var extension_count: u32 = 0;
        // The layer of some distributions is from before it.
        const settings_name = vk.instance_extensions.ext_layer_settings.name;
        const takes_settings = options.validation and
            try has_extension(&base, validation_layer, settings_name);
        device.validates_by_buffer = options.validation and !takes_settings;
        if (options.validation) {
            extensions[0] = vk.instance_extensions.ext_debug_utils.name;
            extensions[1] = if (takes_settings)
                vk.instance_extensions.ext_layer_settings.name
            else
                vk.instance_extensions.ext_validation_features.name;
            extension_count += 2;
        }
        if (options.display != null) {
            for (window_instance_extensions) |extension| {
                extensions[extension_count] = extension;
                extension_count += 1;
            }
            extensions[extension_count] = if (system.is_windows)
                vk.instance_extensions.khr_win_32_surface.name
            else if (options.x11_visual == null)
                vk.instance_extensions.khr_wayland_surface.name
            else
                vk.instance_extensions.khr_xcb_surface.name;
            extension_count += 1;
            // Without it no surface has other colors, and the windows do without them.
            const name = vk.instance_extensions.ext_swapchain_colorspace.name;
            if (options.is_wide and try has_extension(&base, null, name)) {
                extensions[extension_count] = name;
                extension_count += 1;
            }
        }
        const messenger = device.messenger_info();
        const settings: vk.LayerSettingsCreateInfoEXT = .{
            // Also here, to hear about the instance itself.
            .p_next = &messenger,
            .setting_count = validation_settings.len,
            .p_settings = &validation_settings,
        };
        var features = validation_features;
        features.p_next = &messenger;
        const asked: *const anyopaque = if (takes_settings) &settings else &features;
        const handle = try base.createInstance(&.{
            .p_next = if (options.validation) asked else null,
            .p_application_info = &.{
                .application_version = 0,
                .engine_version = 0,
                .api_version = vk.API_VERSION_1_3.toU32(),
            },
            .enabled_layer_count = if (options.validation) layers.len else 0,
            .pp_enabled_layer_names = &layers,
            .enabled_extension_count = extension_count,
            .pp_enabled_extension_names = &extensions,
        }, null);
        device.instance_wrapper = .load(handle, options.loader);
        device.instance = .init(handle, &device.instance_wrapper);
        errdefer device.instance.destroyInstance(null);
        device.messenger = .null;
        if (options.validation) {
            device.messenger = try device.instance.createDebugUtilsMessengerEXT(&messenger, null);
        }
    }

    /// Of a layer, or of the drivers.
    fn has_extension(
        base: *const vk.BaseWrapper,
        layer: ?[*:0]const u8,
        wanted: [:0]const u8,
    ) !bool {
        var list: [listed_extensions_max]vk.ExtensionProperties = undefined;
        var count: u32 = list.len;
        _ = try base.enumerateInstanceExtensionProperties(layer, &count, &list);
        for (list[0..count]) |extension| {
            if (std.mem.eql(u8, std.mem.sliceTo(&extension.extension_name, 0), wanted)) return true;
        }
        return false;
    }

    /// With more of them than fit, one that is not seen is one that is not there.
    fn has_device_extension(device: *const Device, wanted: [:0]const u8) !bool {
        var list: [device_extensions_max]vk.ExtensionProperties = undefined;
        var count: u32 = list.len;
        const physical = device.physical;
        _ = try device.instance.enumerateDeviceExtensionProperties(physical, null, &count, &list);
        for (list[0..count]) |extension| {
            if (std.mem.eql(u8, std.mem.sliceTo(&extension.extension_name, 0), wanted)) return true;
        }
        return false;
    }

    fn deinit_instance(device: *Device) void {
        if (device.messenger != .null) {
            device.instance.destroyDebugUtilsMessengerEXT(device.messenger, null);
        }
        device.instance.destroyInstance(null);
    }

    fn messenger_info(device: *Device) vk.DebugUtilsMessengerCreateInfoEXT {
        return .{
            .message_severity = .{ .warning_ext = true, .error_ext = true },
            .message_type = .{ .general_ext = true, .validation_ext = true },
            .pfn_user_callback = &on_message,
            .p_user_data = device,
        };
    }

    fn choose(device: *const Device, prefer: @FieldType(Options, "prefer")) !Choice {
        var list: [devices_max]vk.PhysicalDevice = undefined;
        var count: u32 = list.len;
        // With more devices than fit the rest are ignored, which Vulkan calls `incomplete`.
        _ = try device.instance.enumeratePhysicalDevices(&count, &list);
        var best: ?Choice = null;
        var best_score: u32 = 0;
        for (list[0..count]) |physical| {
            const properties = device.instance.getPhysicalDeviceProperties(physical);
            if (properties.api_version < vk.API_VERSION_1_3.toU32()) continue;
            const family = device.find_family(physical) orelse continue;
            const score: u32 = switch (prefer) {
                .software => @intFromBool(properties.device_type == .cpu),
                .fastest => switch (properties.device_type) {
                    .discrete_gpu => 4,
                    .integrated_gpu => 3,
                    .virtual_gpu => 2,
                    else => 1,
                },
            };
            if (score <= best_score) continue;
            // With only one there is nothing to choose, and opening it says what is wrong.
            if (count > 1 and !device.can_show(physical)) continue;
            best = .{ .physical = physical, .family = family };
            best_score = score;
        }
        return best orelse error.NoSuitableDevice;
    }

    /// Whether it has what `init_handle` asks for beyond Vulkan 1.3. A device that does not know
    /// the feature leaves it as it was, and with it come its extension and the one of swapchains.
    fn can_show(device: *const Device, physical: vk.PhysicalDevice) bool {
        if (device.options.display == null) return true;
        var maintenance: vk.PhysicalDeviceSwapchainMaintenance1FeaturesEXT = .{};
        var features: vk.PhysicalDeviceFeatures2 = .{ .p_next = &maintenance, .features = .{} };
        device.instance.getPhysicalDeviceFeatures2(physical, &features);
        return maintenance.swapchain_maintenance_1 == .true;
    }

    /// Whether a window has a size that nobody has to wait for, as in X11 and on Windows. In
    /// Wayland its images give it one.
    pub fn sizes_windows(device: *const Device) bool {
        return system.is_windows or device.options.x11_visual != null;
    }

    /// What the windows of the desktop are for Vulkan. `surface` is the `wl_surface`, the number
    /// that the window has in X11, or its handle on Windows.
    pub fn create_surface(device: *const Device, surface: *anyopaque) !vk.SurfaceKHR {
        const display = device.options.display.?;
        if (system.is_windows) {
            return device.instance.createWin32SurfaceKHR(&.{
                .hinstance = @ptrCast(display),
                .hwnd = @ptrCast(surface),
            }, null);
        }
        if (device.options.x11_visual == null) {
            return device.instance.createWaylandSurfaceKHR(&.{
                .display = @ptrCast(display),
                .surface = @ptrCast(surface),
            }, null);
        }
        return device.instance.createXcbSurfaceKHR(&.{
            .connection = @ptrCast(display),
            .window = @intCast(@intFromPtr(surface)),
        }, null);
    }

    fn find_family(device: *const Device, physical: vk.PhysicalDevice) ?Family {
        var families: [families_max]vk.QueueFamilyProperties = undefined;
        var count: u32 = families.len;
        device.instance.getPhysicalDeviceQueueFamilyProperties(physical, &count, &families);
        for (families[0..count], 0..) |family, position| {
            if (!family.queue_flags.graphics) continue;
            const found: Family = .{
                .index = @intCast(position),
                .timestamp_bits = family.timestamp_valid_bits,
            };
            const display = device.options.display orelse return found;
            const shows = if (system.is_windows)
                device.instance.getPhysicalDeviceWin32PresentationSupportKHR(
                    physical,
                    found.index,
                )
            else if (device.options.x11_visual) |visual|
                device.instance.getPhysicalDeviceXcbPresentationSupportKHR(
                    physical,
                    found.index,
                    @ptrCast(display),
                    visual,
                )
            else
                device.instance.getPhysicalDeviceWaylandPresentationSupportKHR(
                    physical,
                    found.index,
                    @ptrCast(display),
                );
            if (shows == .true) return found;
        }
        return null;
    }

    fn init_handle(device: *Device) !void {
        var maintenance: vk.PhysicalDeviceSwapchainMaintenance1FeaturesEXT = .{
            .swapchain_maintenance_1 = .true,
        };
        const shows = device.options.display != null;
        const features: vk.PhysicalDeviceVulkan13Features = .{
            .p_next = if (shows) &maintenance else null,
            .dynamic_rendering = .true,
            .synchronization_2 = .true,
        };
        var known: vk.PhysicalDeviceFeatures2 = .{ .features = .{} };
        device.instance.getPhysicalDeviceFeatures2(device.physical, &known);
        const mixes = known.features.dual_src_blend;
        device.mixes_each_color = mixes == .true;
        const properties = device.instance.getPhysicalDeviceProperties(device.physical);
        device.marks_lines = known.features.logic_op == .true and switch (device.options.lines) {
            .own_memory => properties.device_type == .discrete_gpu,
            .any => true,
            .none => false,
        };
        const wanted: vk.PhysicalDeviceFeatures = .{
            .dual_src_blend = mixes,
            .logic_op = if (device.marks_lines) .true else .false,
        };
        const changes = vk.device_extensions.khr_incremental_present.name;
        device.tells_changes = shows and try device.has_device_extension(changes);
        const extensions = window_device_extensions ++ [_][*:0]const u8{changes};
        const window_count: u32 = window_device_extensions.len;
        const extension_count = if (shows) window_count + @intFromBool(device.tells_changes) else 0;
        const priority: f32 = 1;
        const handle = try device.instance.createDevice(device.physical, &.{
            .p_next = &features,
            .queue_create_info_count = 1,
            .p_queue_create_infos = &.{.{
                .queue_family_index = device.family,
                .queue_count = 1,
                .p_queue_priorities = @ptrCast(&priority),
            }},
            .enabled_extension_count = extension_count,
            .pp_enabled_extension_names = &extensions,
            .p_enabled_features = &wanted,
        }, null);
        const loader = device.instance_wrapper.dispatch.vkGetDeviceProcAddr.?;
        device.device_wrapper = .load(handle, loader);
        device.handle = .init(handle, &device.device_wrapper);
        device.queue = device.handle.getDeviceQueue(device.family, 0);
        device.name = properties.device_name;
        device.side_max = properties.limits.max_image_dimension_2d;
        const measures = device.timestamp_bits > 0;
        device.timestamp_period_ns = if (measures) properties.limits.timestamp_period else null;
    }

    /// The first kind of memory in `wishes` that the GPU has, and has room in.
    pub fn allocate(
        device: *const Device,
        requirements: vk.MemoryRequirements,
        wishes: []const vk.MemoryPropertyFlags,
    ) !vk.DeviceMemory {
        assert(wishes.len > 0);
        const types = device.memory.memory_types[0..device.memory.memory_type_count];
        var left = requirements.memory_type_bits;
        var is_full = false;
        for (wishes) |wish| {
            for (types, 0..) |kind, index| {
                const bit = @as(u32, 1) << @intCast(index);
                if (left & bit == 0) continue;
                if (!kind.property_flags.contains(wish)) continue;
                left &= ~bit;
                return device.handle.allocateMemory(&.{
                    .allocation_size = requirements.size,
                    .memory_type_index = @intCast(index),
                }, null) catch |failure| switch (failure) {
                    error.OutOfDeviceMemory => {
                        is_full = true;
                        continue;
                    },
                    else => failure,
                };
            }
        }
        return if (is_full) error.OutOfDeviceMemory else error.NoSuitableMemory;
    }
};

/// Of the computer, for what the CPU writes and the GPU reads once (ADR 0152). A card that rests
/// has a slow link, and whoever writes to its memory waits for it. With a cache it is written
/// fastest.
pub const written_memory = [_]vk.MemoryPropertyFlags{
    .{ .host_visible = true, .host_coherent = true, .host_cached = true },
    .{ .host_visible = true, .host_coherent = true },
};

/// Memory that the CPU sees too, mapped for as long as it exists.
pub const Buffer = struct {
    handle: vk.Buffer = .null,
    memory: vk.DeviceMemory = .null,
    bytes: []u8 = &.{},

    pub fn init(
        device: *const Device,
        size: u32,
        usage: vk.BufferUsageFlags,
        wishes: []const vk.MemoryPropertyFlags,
    ) !Buffer {
        assert(size > 0);
        var buffer: Buffer = .{};
        errdefer buffer.deinit(device);
        buffer.handle = try device.handle.createBuffer(&.{
            .size = size,
            .usage = usage,
            .sharing_mode = .exclusive,
        }, null);
        const requirements = device.handle.getBufferMemoryRequirements(buffer.handle);
        buffer.memory = try device.allocate(requirements, wishes);
        try device.handle.bindBufferMemory(buffer.handle, buffer.memory, 0);
        const mapped = try device.handle.mapMemory(buffer.memory, 0, vk.WHOLE_SIZE, .{});
        const bytes: [*]u8 = @ptrCast(mapped orelse return error.MemoryMapFailed);
        buffer.bytes = bytes[0..size];
        return buffer;
    }

    /// Freeing the memory also unmaps it.
    pub fn deinit(buffer: *Buffer, device: *const Device) void {
        device.handle.destroyBuffer(buffer.handle, null);
        device.handle.freeMemory(buffer.memory, null);
        buffer.* = .{};
    }
};

/// Whether creating everything again may help. Any other failure is for the caller.
pub fn is_lost(failure: anyerror) bool {
    return switch (failure) {
        error.DeviceLost, error.SurfaceLostKHR => true,
        else => false,
    };
}

pub const color_range: vk.ImageSubresourceRange = .{
    .aspect_mask = .{ .color = true },
    .base_mip_level = 0,
    .level_count = 1,
    .base_array_layer = 0,
    .layer_count = 1,
};

fn on_message(
    _: vk.DebugUtilsMessageSeverityFlagsEXT,
    _: vk.DebugUtilsMessageTypeFlagsEXT,
    data: ?*const vk.DebugUtilsMessengerCallbackDataEXT,
    context: ?*anyopaque,
) callconv(vk.vulkan_call_conv) vk.Bool32 {
    const device: *Device = @ptrCast(@alignCast(context.?));
    const before = device.message_count.fetchAdd(1, .monotonic);
    const message = if (data) |value| value.p_message orelse "" else "";
    const prints = device.options.prints_messages and before < messages_printed_max;
    if (prints) std.debug.print("vulkan: {s}\n", .{message});
    return .false;
}
