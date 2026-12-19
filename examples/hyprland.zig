//! What Hyprland 0.57 says and how to ask it. Its titles and names come from any program, and an
//! answer may be cut, so nothing here trusts a byte: what cannot be read is null.

const std = @import("std");

pub const workspaces_max = 16;

/// A text with a limit, which can be kept in the state of an entity.
pub fn Name(comptime size_max: u32) type {
    return struct {
        const Self = @This();

        bytes: [size_max]u8 = @splat(0),
        size: u32 = 0,
        is_cut: bool = false,

        /// In one line, with a mark where it was cut. Not a half letter at the end either.
        pub fn of(text: []const u8) Self {
            const mark = "\u{2026}";
            var name: Self = .{ .is_cut = text.len > size_max };
            var size: u32 = @intCast(@min(text.len, size_max));
            if (name.is_cut) {
                size = size_max - mark.len;
                // A byte that starts with 10 goes on with the letter before it. They are 4 at most.
                for (0..3) |_| if (text[size] & 0xc0 == 0x80) {
                    size -= 1;
                };
            }
            for (text[0..size], name.bytes[0..size]) |byte, *clean| {
                clean.* = if (std.ascii.isControl(byte)) ' ' else byte;
            }
            if (name.is_cut) {
                @memcpy(name.bytes[size..][0..mark.len], mark);
                size += mark.len;
            }
            name.size = size;
            return name;
        }

        pub fn slice(name: *const Self) []const u8 {
            return name.bytes[0..name.size];
        }
    };
}

pub const Workspace = struct {
    key: u64,
    /// Zero for one that only has a name.
    id: u32,
    name: Name(48),

    /// The same workspace always has the same key, whatever the others do.
    fn key_of(id: u32, name: []const u8) u64 {
        if (id > 0) return id;
        return std.hash.Wyhash.hash(0, name) | 1 << 63;
    }
};

pub const Workspaces = struct {
    list: [workspaces_max]Workspace = undefined,
    count: u32 = 0,
    /// Null while no one is active, as on a special one.
    active: ?u64 = null,

    pub fn find(workspaces: *const Workspaces, key: u64) ?*const Workspace {
        for (workspaces.list[0..workspaces.count]) |*workspace| {
            if (workspace.key == key) return workspace;
        }
        return null;
    }
};

pub const Title = Name(256);

/// Something that the bar shows has changed.
pub const Event = union(enum) {
    /// It says so little that asking again is simpler, and then nothing can drift apart.
    workspaces,
    title: Title,

    pub fn parse(line: []const u8) ?Event {
        const middle = std.mem.indexOf(u8, line, ">>") orelse return null;
        const name = line[0..middle];
        const data = line[middle + 2 ..];
        if (std.mem.eql(u8, name, "activewindow")) {
            // The class comes first. A title may have commas too.
            const comma = std.mem.indexOfScalar(u8, data, ',') orelse return null;
            return .{ .title = .of(data[comma + 1 ..]) };
        }
        for ([_][]const u8{
            "createworkspacev2", "destroyworkspacev2", "focusedmonv2",
            "moveworkspacev2",   "renameworkspace",    "workspacev2",
        }) |other| if (std.mem.eql(u8, name, other)) return .workspaces;
        return null;
    }
};

pub const ask_workspaces = "[[BATCH]]j/activeworkspace;j/workspaces";
pub const ask_title = "j/activewindow";

const Answer = struct { id: i64 = 0, type: []const u8 = "", name: []const u8 = "" };

/// Both answers or none, so that the active one is always in the list. `scratch` needs some times
/// the size of the answer.
pub fn parse_workspaces(answer: []const u8, scratch: []u8) ?Workspaces {
    const separator = "\n\n\n";
    const middle = std.mem.indexOf(u8, answer, separator) orelse return null;
    var memory: std.heap.FixedBufferAllocator = .init(scratch);
    const active = parse_json(Answer, answer[0..middle], &memory) orelse return null;
    const all = parse_json([]const Answer, answer[middle + separator.len ..], &memory) orelse
        return null;
    var workspaces: Workspaces = .{};
    for (all) |each| {
        if (std.mem.eql(u8, each.type, "special")) continue;
        if (each.name.len == 0) continue;
        if (workspaces.count == workspaces_max) break;
        const id = std.math.cast(u32, each.id) orelse 0;
        workspaces.list[workspaces.count] = .{
            .key = Workspace.key_of(id, each.name),
            .id = id,
            .name = .of(each.name),
        };
        workspaces.count += 1;
    }
    std.mem.sort(Workspace, workspaces.list[0..workspaces.count], {}, goes_before);
    const key = Workspace.key_of(std.math.cast(u32, active.id) orelse 0, active.name);
    if (workspaces.find(key) != null) workspaces.active = key;
    return workspaces;
}

/// The numbers in their order, and then those with only a name.
fn goes_before(_: void, left: Workspace, right: Workspace) bool {
    if (left.id != right.id) {
        if (left.id == 0 or right.id == 0) return right.id == 0;
        return left.id < right.id;
    }
    return std.mem.order(u8, left.name.slice(), right.name.slice()) == .lt;
}

/// Without a window there is an empty answer, and then the title is empty too.
pub fn parse_title(answer: []const u8, scratch: []u8) ?Title {
    var memory: std.heap.FixedBufferAllocator = .init(scratch);
    const window = parse_json(struct { title: []const u8 = "" }, answer, &memory) orelse
        return null;
    return .of(window.title);
}

fn parse_json(
    comptime T: type,
    answer: []const u8,
    memory: *std.heap.FixedBufferAllocator,
) ?T {
    const allocator = memory.allocator();
    const text = allocator.dupe(u8, answer) catch return null;
    if (!std.unicode.utf8ValidateSlice(text)) {
        // One program with a bad title must not hide the rest. JSON allows only good letters.
        for (text) |*byte| if (!std.ascii.isAscii(byte.*)) {
            byte.* = '?';
        };
    }
    return std.json.parseFromSliceLeaky(T, allocator, text, .{
        .ignore_unknown_fields = true,
        .duplicate_field_behavior = .use_last,
    }) catch null;
}

/// Each byte of a name takes 4 at most.
pub const focus_size_max = 64 + 4 * 48;

/// In this version a dispatch is a line of Lua. Null for a name that was cut, because going there
/// would make another workspace.
pub fn write_focus(workspace: *const Workspace, buffer: *[focus_size_max]u8) ?[]const u8 {
    var writer: std.Io.Writer = .fixed(buffer);
    print_focus(workspace, &writer) catch return null;
    return writer.buffered();
}

fn print_focus(workspace: *const Workspace, writer: *std.Io.Writer) !void {
    if (workspace.id > 0) {
        return writer.print("dispatch hl.dsp.focus({{workspace={d}}})", .{workspace.id});
    }
    if (workspace.name.is_cut) return error.NameIsCut;
    try writer.writeAll("dispatch hl.dsp.focus({workspace=\"name:");
    for (workspace.name.slice()) |byte| {
        // A name is text and must never end up as code.
        if (std.ascii.isAlphanumeric(byte)) {
            try writer.writeByte(byte);
        } else {
            try writer.print("\\{d:0>3}", .{byte});
        }
    }
    try writer.writeAll("\"})");
}

test "hyprland: a line that says nothing known is nothing" {
    const lines = [_][]const u8{ "", ">", ">>", "a>>b", "activewindow>>", "workspacev2", "\xff>>" };
    for (lines) |line| try std.testing.expectEqual(null, Event.parse(line));
    try std.testing.expectEqual(.workspaces, std.meta.activeTag(Event.parse("workspacev2>>3,3").?));
    const title = Event.parse("activewindow>>kitty,a, b>>c\td\xff").?.title;
    try std.testing.expectEqualStrings("a, b>>c d\xff", title.slice());
    try std.testing.expectEqualStrings("", Event.parse("activewindow>>,").?.title.slice());
}

test "hyprland: a long name is cut between two letters" {
    const Short = Name(8);
    try std.testing.expectEqualStrings("12345678", Short.of("12345678").slice());
    try std.testing.expectEqualStrings("12345…", Short.of("123456789").slice());
    try std.testing.expectEqualStrings("1234…", Short.of("1234ñ6789").slice());
    try std.testing.expectEqualStrings("12…", Short.of("12😀6789").slice());
    // Bytes that only go on with a letter that never started.
    const broken: [9]u8 = @splat(0x80);
    try std.testing.expectEqual(5, Short.of(&broken).size);
}

const answer_good =
    \\{"id": 3, "type": "normal", "name": "web"}
++ "\n\n\n" ++
    \\[{"id": 10, "type": "normal", "name": "10", "windows": 0},
    \\ {"type": "normal", "name": "we\"b"}, {"type": "special", "name": "special:magic"},
    \\ {"id": 3, "type": "normal", "name": "web"}, {"id": -5, "type": "normal", "name": "a"}]
;

test "hyprland: the workspaces come in order, without the special ones" {
    var scratch: [8192]u8 = undefined;
    const workspaces = parse_workspaces(answer_good, &scratch).?;
    const expected = [_][]const u8{ "web", "10", "a", "we\"b" };
    try std.testing.expectEqual(expected.len, workspaces.count);
    for (expected, workspaces.list[0..expected.len]) |name, workspace| {
        try std.testing.expectEqualStrings(name, workspace.name.slice());
    }
    try std.testing.expectEqual(3, workspaces.active);
}

test "hyprland: an answer cut anywhere is nothing, and so is any other nonsense" {
    var scratch: [8192]u8 = undefined;
    for (0..answer_good.len) |size| {
        try std.testing.expectEqual(null, parse_workspaces(answer_good[0..size], &scratch));
    }
    for ([_][]const u8{
        "unknown request",       "{}\n\n\n{}",             "[]\n\n\n[]",
        "{}\n\n\n[{\"id\":{}}]", "{\"id\":1e999}\n\n\n[]", "{}\n\n\n[1]",
    }) |answer| try std.testing.expectEqual(null, parse_workspaces(answer, &scratch));
    try std.testing.expectEqual(null, parse_workspaces(answer_good, scratch[0..100]));
    try std.testing.expectEqual(null, parse_title("", &scratch));
    try std.testing.expectEqualStrings("", parse_title("{}", &scratch).?.slice());
    const bad = parse_title("{\"title\": \"a\xff\\nb\"}", &scratch).?;
    try std.testing.expectEqualStrings("a? b", bad.slice());
}

test "hyprland: one workspace more than fits is left out" {
    var answer: [4096]u8 = undefined;
    var scratch: [32768]u8 = undefined;
    for ([_]u32{ 0, workspaces_max, workspaces_max + 1 }) |count| {
        var writer: std.Io.Writer = .fixed(&answer);
        try writer.writeAll("{\"id\": 1, \"name\": \"1\"}\n\n\n[");
        for (1..count + 1) |id| {
            if (id > 1) try writer.writeAll(",");
            try writer.print("{{\"id\": {d}, \"name\": \"{d}\"}}", .{ id, id });
        }
        try writer.writeAll("]");
        const workspaces = parse_workspaces(writer.buffered(), &scratch).?;
        try std.testing.expectEqual(@min(count, workspaces_max), workspaces.count);
    }
}

test "hyprland: a name never becomes code" {
    var buffer: [focus_size_max]u8 = undefined;
    const numbered: Workspace = .{ .key = 3, .id = 3, .name = .of("web") };
    const simple = "dispatch hl.dsp.focus({workspace=3})";
    try std.testing.expectEqualStrings(simple, write_focus(&numbered, &buffer).?);
    const hostile: Workspace = .{ .key = 1 << 63, .id = 0, .name = .of("a\"})") };
    const escaped = "dispatch hl.dsp.focus({workspace=\"name:a\\034\\125\\041\"})";
    try std.testing.expectEqualStrings(escaped, write_focus(&hostile, &buffer).?);
    const quotes: [49]u8 = @splat('"');
    const longest: Workspace = .{ .key = 1 << 63, .id = 0, .name = .of(quotes[0..48]) };
    try std.testing.expect(write_focus(&longest, &buffer) != null);
    const cut: Workspace = .{ .key = 1 << 63, .id = 0, .name = .of(&quotes) };
    try std.testing.expectEqual(null, write_focus(&cut, &buffer));
}
