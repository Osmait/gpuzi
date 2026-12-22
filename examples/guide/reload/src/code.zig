//! The views as a library, which the open window loads again after each change.

const gpuzi = @import("gpuzi");
const views = @import("views.zig");

comptime {
    gpuzi.export_code(views.entities);
}
