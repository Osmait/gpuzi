const gpuzi = @import("gpuzi");

comptime {
    gpuzi.export_code(@import("counted").entities);
}
