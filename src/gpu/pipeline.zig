//! The only pipeline (ADR 0004). Its instance format is `scene.Primitive`.

const vk = @import("vulkan");
const scene = @import("scene");
const stdx = @import("stdx");
const Device = @import("device.zig").Device;

const attributes = [_]vk.VertexInputAttributeDescription{
    attribute(0, .r32g32b32a32_sfloat, "bounds"),
    attribute(1, .r32g32b32a32_sfloat, "clip"),
    attribute(2, .r32g32b32a32_sfloat, "parameters"),
    attribute(3, .r8g8b8a8_unorm, "color"),
    attribute(4, .r8g8b8a8_unorm, "border_color"),
    attribute(5, .r32_uint, "kind"),
    attribute(6, .r8g8b8a8_unorm, "name"),
};

fn attribute(
    location: u32,
    format: vk.Format,
    comptime field: []const u8,
) vk.VertexInputAttributeDescription {
    return .{
        .binding = 0,
        .location = location,
        .format = format,
        .offset = @offsetOf(scene.Primitive, field),
    };
}

/// Over what is already there. Colors come out of the shader multiplied by their alpha.
const blend: vk.PipelineColorBlendAttachmentState = .{
    .blend_enable = .true,
    .src_color_blend_factor = .one,
    .dst_color_blend_factor = .one_minus_src_alpha,
    .color_blend_op = .add,
    .src_alpha_blend_factor = .one,
    .dst_alpha_blend_factor = .one_minus_src_alpha,
    .alpha_blend_op = .add,
    .color_write_mask = .{ .r = true, .g = true, .b = true, .a = true },
};

/// The shader also says how much of each color is covered, so red, green and blue can be mixed
/// each one in its own way.
const blend_stripes: vk.PipelineColorBlendAttachmentState = .{
    .blend_enable = .true,
    .src_color_blend_factor = .one,
    .dst_color_blend_factor = .one_minus_src1_color,
    .color_blend_op = .add,
    .src_alpha_blend_factor = .one,
    .dst_alpha_blend_factor = .one_minus_src1_alpha,
    .alpha_blend_op = .add,
    .color_write_mask = .{ .r = true, .g = true, .b = true, .a = true },
};

const vertex_input: vk.PipelineVertexInputStateCreateInfo = .{
    .vertex_binding_description_count = 1,
    .p_vertex_binding_descriptions = &.{.{
        .binding = 0,
        .stride = @sizeOf(scene.Primitive),
        .input_rate = .instance,
    }},
    .vertex_attribute_description_count = attributes.len,
    .p_vertex_attribute_descriptions = &attributes,
};

pub const rasterization: vk.PipelineRasterizationStateCreateInfo = .{
    .depth_clamp_enable = .false,
    .rasterizer_discard_enable = .false,
    .polygon_mode = .fill,
    .front_face = .clockwise,
    .depth_bias_enable = .false,
    .depth_bias_constant_factor = 0,
    .depth_bias_clamp = 0,
    .depth_bias_slope_factor = 0,
    .line_width = 1,
};

pub const multisample: vk.PipelineMultisampleStateCreateInfo = .{
    .rasterization_samples = .{ .@"1" = true },
    .sample_shading_enable = .false,
    .min_sample_shading = 1,
    .alpha_to_coverage_enable = .false,
    .alpha_to_one_enable = .false,
};

pub fn create_pipeline(
    device: *const Device,
    layout: vk.PipelineLayout,
    format: vk.Format,
    smoothing: stdx.Smoothing,
    narrows: bool,
) !vk.Pipeline {
    const vertex = try create_shader(device, "primitive.vert");
    defer device.handle.destroyShaderModule(vertex, null);
    // Without it stripes are drawn as grays.
    const has_stripes = smoothing == .stripes and device.mixes_each_color;
    const fragment = if (has_stripes)
        try create_shader(device, "primitive_stripes.frag")
    else
        try create_shader(device, "primitive.frag");
    defer device.handle.destroyShaderModule(fragment, null);
    const constants: vk.Bool32 = if (narrows) .true else .false;
    const specialized: vk.SpecializationInfo = .{
        .map_entry_count = 1,
        .p_map_entries = &.{.{ .constant_id = 0, .offset = 0, .size = @sizeOf(vk.Bool32) }},
        .data_size = @sizeOf(vk.Bool32),
        .p_data = &constants,
    };
    const stages = [_]vk.PipelineShaderStageCreateInfo{
        .{ .stage = .{ .vertex = true }, .module = vertex, .p_name = "main" },
        .{
            .stage = .{ .fragment = true },
            .module = fragment,
            .p_name = "main",
            .p_specialization_info = &specialized,
        },
    };
    const dynamic = [_]vk.DynamicState{ .viewport, .scissor };
    const rendering: vk.PipelineRenderingCreateInfo = .{
        .view_mask = 0,
        .color_attachment_count = 1,
        .p_color_attachment_formats = &.{format},
        .depth_attachment_format = .undefined,
        .stencil_attachment_format = .undefined,
    };
    var pipelines: [1]vk.Pipeline = undefined;
    _ = try device.handle.createGraphicsPipelines(.null, &.{.{
        .p_next = &rendering,
        .stage_count = stages.len,
        .p_stages = &stages,
        .p_vertex_input_state = &vertex_input,
        .p_input_assembly_state = &.{
            .topology = .triangle_strip,
            .primitive_restart_enable = .false,
        },
        .p_viewport_state = &.{ .viewport_count = 1, .scissor_count = 1 },
        .p_rasterization_state = &rasterization,
        .p_multisample_state = &multisample,
        .p_color_blend_state = &.{
            .logic_op_enable = .false,
            .logic_op = .copy,
            .attachment_count = 1,
            .p_attachments = &.{if (has_stripes) blend_stripes else blend},
            .blend_constants = .{ 0, 0, 0, 0 },
        },
        .p_dynamic_state = &.{
            .dynamic_state_count = dynamic.len,
            .p_dynamic_states = &dynamic,
        },
        .layout = layout,
        .subpass = 0,
        .base_pipeline_index = -1,
    }}, null, &pipelines);
    return pipelines[0];
}

pub fn create_shader(device: *const Device, comptime name: []const u8) !vk.ShaderModule {
    const code align(4) = @embedFile(name).*;
    return device.handle.createShaderModule(&.{
        .code_size = code.len,
        .p_code = @ptrCast(&code),
    }, null);
}
