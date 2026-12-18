//! xoshiro256++ seeded by splitmix64. Ours, so that a seed keeps meaning the same run after an
//! update of the standard library.

const std = @import("std");
const assert = @import("assert.zig").assert;

pub const Prng = struct {
    state: [4]u64,

    pub fn init(seed: u64) Prng {
        var mixer = seed;
        var prng: Prng = .{ .state = undefined };
        for (&prng.state) |*word| {
            mixer +%= 0x9e3779b97f4a7c15;
            var mixed = mixer;
            mixed = (mixed ^ (mixed >> 30)) *% 0xbf58476d1ce4e5b9;
            mixed = (mixed ^ (mixed >> 27)) *% 0x94d049bb133111eb;
            word.* = mixed ^ (mixed >> 31);
        }
        assert(prng.state[0] | prng.state[1] | prng.state[2] | prng.state[3] != 0);
        return prng;
    }

    pub fn next(prng: *Prng) u64 {
        const state = &prng.state;
        const result = std.math.rotl(u64, state[0] +% state[3], 23) +% state[0];
        const shifted = state[1] << 17;
        state[2] ^= state[0];
        state[3] ^= state[1];
        state[1] ^= state[2];
        state[0] ^= state[3];
        state[2] ^= shifted;
        state[3] = std.math.rotl(u64, state[3], 45);
        return result;
    }

    /// Uniform in `0..limit`, without modulo bias.
    pub fn below(prng: *Prng, limit: u32) u32 {
        assert(limit > 0);
        // The retry probability is below one half, so 64 rounds never happen in practice.
        const threshold = (0 -% limit) % limit;
        for (0..64) |_| {
            const product = (prng.next() >> 32) * @as(u64, limit);
            if (@as(u32, @truncate(product)) >= threshold) return @intCast(product >> 32);
        }
        @panic("the generator is broken");
    }

    /// Uniform in `first..=last`.
    pub fn between(prng: *Prng, first: u32, last: u32) u32 {
        assert(first <= last);
        assert(last - first < std.math.maxInt(u32));
        return first + prng.below(last - first + 1);
    }

    pub fn chance(prng: *Prng, percent: u32) bool {
        assert(percent <= 100);
        return prng.below(100) < percent;
    }
};

test "prng: a seed always gives the same numbers" {
    // Changing these numbers makes every recorded seed mean something else.
    var prng = Prng.init(1);
    try std.testing.expectEqual(0xcfc5d07f6f03c29b, prng.next());
    try std.testing.expectEqual(0xbf424132963fe08d, prng.next());
}

test "prng: below covers its range and never reaches the limit" {
    var prng = Prng.init(7);
    var seen: [5]u32 = @splat(0);
    for (0..5_000) |_| seen[prng.below(5)] += 1;
    for (seen) |count| try std.testing.expect(count > 800);
    try std.testing.expectEqual(0, prng.below(1));
}
