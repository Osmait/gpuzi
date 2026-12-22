//! The views of the chat as a library, which its open window loads again after each change.

const gpuzi = @import("gpuzi");
const view = @import("chat_view.zig");

comptime {
    gpuzi.export_code(view.entities);
}
