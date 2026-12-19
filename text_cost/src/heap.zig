//! Stands before the heap of libc to count what the libraries ask for.

extern fn __libc_malloc(usize) ?*anyopaque;
extern fn __libc_calloc(usize, usize) ?*anyopaque;
extern fn __libc_realloc(?*anyopaque, usize) ?*anyopaque;
extern fn __libc_free(?*anyopaque) void;

pub var calls: u64 = 0;
pub var bytes: u64 = 0;

export fn malloc(size: usize) ?*anyopaque {
    calls += 1;
    bytes += size;
    return __libc_malloc(size);
}

export fn calloc(count: usize, size: usize) ?*anyopaque {
    calls += 1;
    bytes += count * size;
    return __libc_calloc(count, size);
}

export fn realloc(memory: ?*anyopaque, size: usize) ?*anyopaque {
    calls += 1;
    bytes += size;
    return __libc_realloc(memory, size);
}

export fn free(memory: ?*anyopaque) void {
    __libc_free(memory);
}

pub const Mark = struct {
    calls: u64,
    bytes: u64,

    pub fn now() Mark {
        return .{ .calls = calls, .bytes = bytes };
    }

    pub fn since(mark: Mark) Mark {
        return .{ .calls = calls - mark.calls, .bytes = bytes - mark.bytes };
    }
};

/// Straight to the heap, without counting: it stands for an allocator of ours.
pub fn raw_alloc(size: usize) ?[*]u8 {
    return @ptrCast(__libc_malloc(size) orelse return null);
}

pub fn raw_free(memory: [*]u8) void {
    __libc_free(memory);
}
