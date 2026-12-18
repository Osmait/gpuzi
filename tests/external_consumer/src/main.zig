const trazo = @import("trazo");

pub fn main() !void {
    if (trazo.version.major != 0) return error.UnexpectedVersion;
}
