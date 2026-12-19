const gpuzi = @import("gpuzi");

pub fn main() !void {
    if (gpuzi.version.major != 0) return error.UnexpectedVersion;
}
