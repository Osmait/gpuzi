//! Loads the code of an app again while its window is open, with the state that it has (ADR 0065).
//!
//! The app compiles its views as a library too, and says where it is. When the compiler writes that
//! file, the code in it takes the place of the one that runs. If it cannot, the old one goes on.

const std = @import("std");
const core = @import("core");
const platform = @import("platform");
const stdx = @import("stdx");
const ChannelIndex = platform.ChannelIndex;
const assert = stdx.assert;

/// What a library says of itself. Its layout is the one of C, so that two programs that agree on
/// nothing else can read it.
const Code = extern struct {
    version: u32 = version_now,
    kind_count: u32,
    /// What both have to agree on before anything else is touched.
    shared: u64,
    kinds: [*]const core.Kind,

    const version_now = 1;
};

const symbol = "gpuzi_code";

/// In the root of the library: `comptime { gpuzi.export_code(entities); }`, with the same list that
/// the app gives to `Ui`.
pub fn export_code(comptime entities: []const core.Kind) void {
    const Said = struct {
        const code: Code = .{
            .kind_count = entities.len,
            .shared = core.shared_shape(),
            .kinds = entities.ptr,
        };

        fn say() callconv(.c) *const Code {
            return &code;
        }
    };
    if (!core.can_reload) @compileError("only a debug build loads its code again");
    @export(&Said.say, .{ .name = symbol });
}

pub const Reload = struct {
    path: []const u8,
    /// In the channels of the app, after its own.
    channel: ChannelIndex,
    watch: ?platform.FileWatch = null,
    /// How many times other code took the place of the one that ran.
    count: u32 = 0,
    last: Outcome = .nothing_yet,
    /// The type that could not go on, or empty.
    culprit: []const u8 = "",
    copies: Copies = .{},

    const Copies = platform.CodeCopies orelse struct {};

    pub const Options = struct {
        /// The library with the views of the app. It does not need to be there yet. The words have
        /// to stay while the app runs.
        path: []const u8,
    };

    pub const Outcome = enum {
        nothing_yet,
        loaded,
        /// It is not a library, or it is only half of one.
        not_loaded,
        /// It was compiled with another gpuzi, another Zig, or in another mode.
        other_gpuzi,
        /// There is a type that this app did not start with.
        new_type,
        /// What a type keeps is not as it was.
        other_shape,
    };

    pub const line_max = 64;

    pub fn init(options: Options, channel: ChannelIndex) Reload {
        return .{ .path = options.path, .channel = channel };
    }

    /// When the app starts to run. With a script there is no thread, and the script says it.
    pub fn start(reload: *Reload, channels: *platform.Channels) void {
        if (channels.is_open(reload.channel)) return;
        const end = channels.open_pair(reload.channel, .lines) orelse return;
        reload.watch = platform.FileWatch.start(reload.path, end) catch null;
        if (reload.watch == null) {
            stdx.log.warn("nobody watches {s}: is its folder there?", .{reload.path});
        }
    }

    pub fn deinit(reload: *Reload, channels: *platform.Channels) void {
        channels.close(reload.channel);
        if (reload.watch) |*watch| watch.deinit();
        if (comptime platform.CodeCopies != null) reload.copies.deinit();
        reload.* = undefined;
    }

    /// The file is another one. No handler may be running.
    pub fn load(reload: *Reload, store: *core.Store) void {
        reload.culprit = "";
        reload.last = reload.take(store);
        const file = std.fs.path.basename(reload.path);
        switch (reload.last) {
            .nothing_yet => unreachable,
            .loaded => {
                reload.count += 1;
                stdx.log.info("{s}: the new code runs", .{file});
            },
            .not_loaded => stdx.log.warn("{s}: it is not a library with code of gpuzi", .{file}),
            .other_gpuzi => stdx.log.warn(
                "{s}: it was compiled with another gpuzi or in another way. Start the app again",
                .{file},
            ),
            .new_type => stdx.log.warn(
                "{s}: {s} is new, and the app has no room for it. The old code goes on. " ++
                    "Start the app again",
                .{ file, reload.culprit },
            ),
            .other_shape => stdx.log.warn(
                "{s}: what {s} keeps is not as it was. The old code goes on. Start the app again",
                .{ file, reload.culprit },
            ),
        }
    }

    fn take(reload: *Reload, store: *core.Store) Outcome {
        // It is never closed: the state may point to words that are in it, and its lines are looked
        // for in the file.
        const library = reload.open_copy(reload.path) orelse return .not_loaded;
        const said = platform.find_symbol(library, symbol) orelse {
            // Nothing points into this one.
            platform.close_library(library);
            return .not_loaded;
        };
        const say: *const fn () callconv(.c) *const Code = @ptrCast(@alignCast(said));
        const code = say();
        if (code.version != Code.version_now) return .other_gpuzi;
        if (code.shared != core.shared_shape()) return .other_gpuzi;
        store.replace_code(code.kinds[0..code.kind_count], &reload.culprit) catch |failure| {
            return switch (failure) {
                error.NewType => .new_type,
                error.OtherShape => .other_shape,
            };
        };
        return .loaded;
    }

    /// The loader gives back the library that it has when the file is the same one, and the
    /// compiler may write over it. So each time it is a copy in memory, which has no name.
    fn open_copy(reload: *Reload, from: []const u8) ?*anyopaque {
        if (comptime platform.CodeCopies != null) return reload.copies.open(from);
        const io = std.Options.debug_io;
        const file = std.Io.Dir.cwd().openFile(io, from, .{}) catch return null;
        defer file.close(io);
        const size = (file.stat(io) catch return null).size;
        const created = std.c.memfd_create("gpuzi code", std.os.linux.MFD.CLOEXEC);
        if (created < 0) return null;
        var offset: i64 = 0;
        while (offset < size) {
            const left: usize = @intCast(size - @as(u64, @intCast(offset)));
            if (std.c.sendfile(created, file.handle, &offset, left) <= 0) {
                _ = std.c.close(created);
                return null;
            }
        }
        // The loader does not look, and ends the program when it reads after the end of the file.
        if (!is_whole_library(created, size)) {
            _ = std.c.close(created);
            return null;
        }
        var name: [32]u8 = undefined;
        const place = std.fmt.bufPrintSentinel(&name, "/proc/self/fd/{d}", .{created}, 0) catch
            unreachable;
        const library = std.c.dlopen(place, .{ .NOW = true });
        // Its file stays open, for who looks for the lines of the code.
        if (library == null) {
            const why = if (std.c.dlerror()) |text| std.mem.span(text) else "nobody says why";
            stdx.log.warn("the code was not loaded: {s}", .{why});
            _ = std.c.close(created);
        }
        return library;
    }
};

/// Whether everything that the header of an ELF file names is inside of the file: what is loaded,
/// and each section, because what names the lines of the code is not loaded and may be the last.
fn is_whole_library(file: std.c.fd_t, size: u64) bool {
    var header: [64]u8 = undefined;
    if (!read_at(file, 0, &header)) return false;
    // Of 64 bits, with the lowest byte first, as every processor that we compile for.
    if (!std.mem.startsWith(u8, &header, "\x7fELF\x02\x01")) return false;
    const program_size = std.mem.readInt(u16, header[54..56], .little);
    const program_count = std.mem.readInt(u16, header[56..58], .little);
    const section_size = std.mem.readInt(u16, header[58..60], .little);
    const section_count = std.mem.readInt(u16, header[60..62], .little);
    const sections = std.mem.readInt(u64, header[40..48], .little);
    if (!is_inside(sections, @as(u64, section_size) * section_count, size)) return false;
    var program: [56]u8 = undefined;
    if (program_size != program.len) return false;
    var section: [64]u8 = undefined;
    if (section_count > 0 and section_size != section.len) return false;
    for (0..section_count) |index| {
        if (!read_at(file, sections + index * section.len, &section)) return false;
        const is_in_file = std.mem.readInt(u32, section[4..8], .little) != std.elf.SHT_NOBITS;
        const offset = std.mem.readInt(u64, section[24..32], .little);
        const length = std.mem.readInt(u64, section[32..40], .little);
        if (is_in_file and !is_inside(offset, length, size)) return false;
    }
    const programs = std.mem.readInt(u64, header[32..40], .little);
    if (!is_inside(programs, @as(u64, program_size) * program_count, size)) return false;
    for (0..program_count) |index| {
        if (!read_at(file, programs + index * program.len, &program)) return false;
        const is_loaded = std.mem.readInt(u32, program[0..4], .little) == 1;
        const offset = std.mem.readInt(u64, program[8..16], .little);
        const length = std.mem.readInt(u64, program[32..40], .little);
        if (is_loaded and !is_inside(offset, length, size)) return false;
    }
    return program_count > 0;
}

fn is_inside(offset: u64, length: u64, size: u64) bool {
    return offset <= size and length <= size - offset;
}

fn read_at(file: std.c.fd_t, offset: u64, into: []u8) bool {
    return std.c.pread(file, into.ptr, into.len, @intCast(offset)) == into.len;
}
