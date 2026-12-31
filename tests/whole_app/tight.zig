//! The same apps with hardly any room. An app says its limits once, for what it had in mind, and
//! then somebody opens one thing more. Hardly any test fills them, so what happens there was only
//! known from the errors that people found (ADR 0146).
//!
//! First the app is used with all the room that it wants, to know how much that is. Then the same
//! person does the same in one with less of it, sometimes less than it takes to start. Until
//! something is refused both show the same, and after that the app goes on and rests all the same.

const std = @import("std");
const gpuzi = @import("gpuzi");
const core = @import("core");

const Limits = core.FrameLimits;
const Glyphs = @FieldType(gpuzi.testing.HeadlessApp.Options, "glyphs");

/// What the app that is used now may hold. Null for what it says itself.
pub var limits: ?Limits = null;
/// Since the last time that somebody put it to zero.
pub var refused_count: u32 = 0;
/// For whoever reads which one was not enough.
pub var refused_last: ?core.FrameRefusal = null;

fn refuse(refusal: core.FrameRefusal) void {
    refused_count += 1;
    refused_last = refusal;
}

pub fn prepare(options: *gpuzi.Ui.Options) void {
    const wanted = limits orelse return;
    options.limits = wanted;
    // Usually nobody helps with so few shapes.
    options.drawings.ahead_words = 0;
    options.on_refusal = &refuse;
}

/// The most that a window had at once, of each thing that can be counted from outside.
pub const Peak = struct {
    usage: core.Usage = .{},
    primitives: u32 = 0,

    pub fn note(peak: *Peak, ui: *gpuzi.Ui, app: *const gpuzi.testing.HeadlessApp) void {
        for (0..app.others.len + 1) |index| {
            const window: gpuzi.WindowIndex = .of(index);
            if (index > 0) {
                const other = app.others[index - 1] orelse continue;
                if (!other.is_open) continue;
            }
            peak.primitives = @intCast(@max(peak.primitives, app.shown_in(window).len));
            var walk = ui.inner.frame_of(window).usages() orelse continue;
            var total: core.Usage = .{};
            while (walk.next()) |each| total.add(each.usage);
            inline for (core.Usage.names) |name| {
                const most = &@field(peak.usage, name);
                most.* = @max(most.*, @field(total, name));
            }
        }
    }
};

/// Some of them near what the app took, and the others with plenty. With all of them near, the
/// first one that is full would hide the rest.
pub fn choose(prng: std.Random, usual: Limits, peak: Peak) Limits {
    var chosen = usual;
    const names = @typeInfo(Limits).@"struct".field_names;
    const which = prng.uintLessThan(usize, names.len);
    const also = prng.uintLessThan(usize, names.len);
    inline for (names, 0..) |name, index| {
        if (index == which or index == also) {
            const most: f32 = @floatFromInt(@max(peak_of(peak, name), 1));
            // Below a half it often does not even start, which is worth less.
            const share = 0.4 + prng.float(f32) * 0.8;
            @field(chosen, name) = @max(1, @as(u32, @intFromFloat(@ceil(most * share))));
        }
    }
    chosen.glyphs = std.mem.alignForward(u32, chosen.glyphs, 16);
    return chosen;
}

/// About as many, for those that nobody counts.
fn peak_of(peak: Peak, comptime name: []const u8) u32 {
    if (@hasField(core.Usage, name)) return @field(peak.usage, name);
    return switch (std.meta.stringToEnum(std.meta.FieldEnum(Limits), name).?) {
        .descriptions => peak.usage.nodes,
        .text_size => peak.usage.glyphs,
        .primitives => peak.primitives,
        .hit_areas, .said => peak.usage.nodes / 2,
        .view_depth => 5,
        // The index of an entity, and the apps make them all at the start.
        .entities => 64,
        else => unreachable,
    };
}

/// For the letters and the pictures that are kept drawn. A side is a power of two.
pub fn choose_glyphs(prng: std.Random) Glyphs {
    const usual: Glyphs = .{};
    return switch (prng.uintLessThan(u32, 5)) {
        0 => .{ .letters_side = @as(u32, 32) << prng.uintLessThan(u5, 4) },
        1 => .{ .letters_max = 1 + prng.uintLessThan(u32, 80) },
        2 => .{ .upload_bytes = @as(u32, 256) << prng.uintLessThan(u5, 6) },
        3 => .{ .uploads_max = 1 + prng.uintLessThan(u32, 40) },
        else => usual,
    };
}
