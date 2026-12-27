//! api FILE [--write] [--ledger LEDGER]
//!
//! Writes down all that an app can name, with what each function takes and gives, and compares it
//! with FILE. So nothing of the interface changes without somebody seeing it (R7, ADR 0075).
//! `zig build api -- --write` keeps the new one, which goes with its lines in `docs/migrating.md`.
//!
//! It also looks for types that an app meets and cannot name, because `gpuzi.zig` forgot them.

const std = @import("std");
const gpuzi = @import("gpuzi");
const ledger = @import("ledger");

/// For the types that are made from one of the app.
const Sample = struct {
    state: struct { count: u32 = 0 } = .{},

    pub fn describe(_: *const Sample, _: *const gpuzi.Context(Sample), _: *gpuzi.Builder) !void {}
};

const Named = struct { name: []const u8, type: type };

/// What an app uses only through its functions. Their fields are not of the interface.
const closed = [_]type{
    gpuzi.Handler,           gpuzi.HandlerOf(u32),      gpuzi.testing.ThingChildren,
    gpuzi.testing.Things,    gpuzi.App,                 gpuzi.Ui,
    gpuzi.Context(Sample),   gpuzi.Lease(Sample),       gpuzi.Builder,
    gpuzi.Pen,               gpuzi.Timers,              gpuzi.Reading,
    gpuzi.Channels,          gpuzi.Paths,               gpuzi.IconFinder,
    gpuzi.Kind,              gpuzi.testing.HeadlessApp, gpuzi.testing.Loaded,
    gpuzi.testing.Recording, gpuzi.low.Glyphs,          gpuzi.low.InputState,
    gpuzi.low.Scene,         gpuzi.low.Sources,         gpuzi.low.Clipboard,
    gpuzi.ChannelEnd,        gpuzi.ImageApp,
};

/// Zig has no way to say that something is public only for the rest of the framework. These are,
/// so an app that uses them has no promise.
const hidden = [_]struct { type, []const []const u8 }{
    .{ gpuzi.App, &.{"Other"} },
    .{ gpuzi.Kind, &.{ "find", "Method" } },
    .{ gpuzi.Scroll, &.{"rows"} },
    .{ gpuzi.Timers, &.{ "move_to", "deadline", "advance", "take_due", "Waiting", "Due" } },
    .{ gpuzi.Builder, &.{ "init", "deinit", "clear", "said_of", "Room" } },
    .{ gpuzi.Channels, &.{
        "init",         "deinit",     "start_again", "hear",    "is_behind",
        "prepare_wait", "after_wait", "tell",        "Options",
    } },
    .{ gpuzi.Reading, &.{
        "of", "row_at", "rows", "RowRanges", "kept", "float_of", "child_at", "index_in",
    } },
    .{ gpuzi.photo.Header, &.{"kind"} },
    .{ gpuzi.testing.HeadlessApp, &.{"Other"} },
    .{ gpuzi.testing.Recording, &.{ "start", "add", "end_turn" } },
    .{ @FieldType(gpuzi.TextField, "data"), &.{"editor"} },
    .{ @FieldType(gpuzi.TextArea, "data"), &.{"editor"} },
    .{ @FieldType(gpuzi.MenuButton, "state"), &.{"opened"} },
    .{ @FieldType(gpuzi.ContextMenu, "state"), &.{"opened"} },
    .{ gpuzi.HistoryOptions, &.{"left_out"} },
    .{ gpuzi.GlyphLimits, &.{"side"} },
    // With the queue of the platform, which has no promise.
    .{ gpuzi.low.View, &.{"speak"} },
    .{ gpuzi.low.FloatBox, &.{"touching"} },
    .{ gpuzi.low.Opener, &.{
        "set_menus", "hear", "ask", "press_title_bar_twice", "keep", "hide",
    } },
    .{ gpuzi.low.Glyphs, std.meta.declarations(gpuzi.low.Glyphs) },
    .{ gpuzi.low.Sources, &.{"wanted"} },
    .{ gpuzi.low.Clipboard, &.{"none"} },
    .{ gpuzi.low.Scene, &.{
        "add_glyph",         "add_glyph_in", "add_named_glyph", "add_named_image",
        "add_named_drawing", "add_strip_in",
    } },
};

/// Of the standard library, which has its own promises.
const foreign = [_]type{
    std.mem.Allocator, std.Io,    std.Io.Writer,     std.SemanticVersion, std.mem.Allocator.Error,
    std.Io.Dir,        anyopaque, std.mem.Alignment,
};

const roots = [_]Named{
    .{ .name = "gpuzi", .type = gpuzi },
    .{ .name = "gpuzi.testing", .type = gpuzi.testing },
    .{ .name = "gpuzi.low", .type = gpuzi.low },
};

/// Every public type, also those inside of others, such as `App.Options`.
const known = known: {
    @setEvalBranchQuota(2_000_000);
    var all: []const Named = &.{
        .{ .name = "gpuzi.Context(T)", .type = gpuzi.Context(Sample) },
        .{ .name = "gpuzi.Entity(T)", .type = gpuzi.Entity(Sample) },
        .{ .name = "gpuzi.Lease(T)", .type = gpuzi.Lease(Sample) },
        .{ .name = "gpuzi.HandlerOf(T)", .type = gpuzi.HandlerOf(u32) },
    };
    for (roots) |root| all = all ++ types_in(root, all);
    var index = 0;
    while (index < all.len) : (index += 1) all = all ++ types_in(all[index], all);
    break :known all;
};

/// Some of its functions do not compile for every type, which is what they are for. So only their
/// names are looked at.
fn is_handler(comptime T: type) bool {
    return T == gpuzi.Handler or T == gpuzi.HandlerOf(u32);
}

fn is_hidden(comptime T: type, comptime name: []const u8) bool {
    comptime {
        // The framework calls these two, and the third is `gpuzi.Context` of that type.
        for ([_][]const u8{ "describe", "deinit", "Context" }) |of_views| {
            const is_view = is_container(T) and @hasDecl(T, "describe");
            if (is_view and std.mem.eql(u8, of_views, name)) return true;
        }
        for (hidden) |each| if (each[0] == T) {
            for (each[1]) |other| if (std.mem.eql(u8, other, name)) return true;
        };
        return false;
    }
}

fn types_in(comptime owner: Named, comptime before: []const Named) []const Named {
    comptime {
        if (is_handler(owner.type)) return &.{};
        var found: []const Named = &.{};
        for (decls_of(owner.type)) |name| {
            if (is_hidden(owner.type, name)) continue;
            const value = &@field(owner.type, name);
            if (@TypeOf(value.*) != type) continue;
            const T = value.*;
            if (!is_container(T) or is_foreign(T)) continue;
            const full = owner.name ++ "." ++ name;
            const is_root = for (roots) |root| {
                if (T == root.type) break true;
            } else false;
            if (is_root or place_of(before ++ found, T) != null) continue;
            found = found ++ .{Named{ .name = full, .type = T }};
        }
        // What is written without a name in the code has the one of its field.
        const names, const types = fields_of(owner.type);
        for (names, types) |name, Whole| {
            const Field = switch (@typeInfo(Whole)) {
                .optional => |of| of.child,
                else => Whole,
            };
            const is_of_view = std.mem.eql(u8, name, "state") or std.mem.eql(u8, name, "data");
            const is_nameless = std.mem.find(u8, @typeName(Field), "__") != null;
            if (!is_container(Field) or !(is_of_view or is_nameless)) continue;
            if (is_hidden(owner.type, name) or place_of(before ++ found, Field) != null) continue;
            found = found ++ .{Named{ .name = owner.name ++ "." ++ name, .type = Field }};
        }
        return found;
    }
}

const Fields = struct { []const [:0]const u8, []const type };

/// Those that an app may use.
fn fields_of(comptime T: type) Fields {
    const is_closed = std.mem.findScalar(type, &closed, T) != null;
    return if (is_closed) .{ &.{}, &.{} } else switch (@typeInfo(T)) {
        inline .@"struct", .@"union" => |of| .{ of.field_names, of.field_types },
        else => .{ &.{}, &.{} },
    };
}

fn decls_of(comptime T: type) []const [:0]const u8 {
    return switch (@typeInfo(T)) {
        inline .@"struct", .@"enum", .@"union", .@"opaque" => |of| of.decl_names,
        else => &.{},
    };
}

fn place_of(comptime all: []const Named, comptime T: type) ?usize {
    for (all, 0..) |each, index| if (each.type == T) return index;
    return null;
}

fn is_container(comptime T: type) bool {
    return switch (@typeInfo(T)) {
        .@"struct" => |of| !of.is_tuple,
        .@"enum", .@"union", .@"opaque" => true,
        else => false,
    };
}

fn is_foreign(comptime T: type) bool {
    // Vulkan has its own names, and an app meets them only where it brings its own loader.
    const is_vulkan = std.mem.startsWith(u8, @typeName(T), "vk.");
    return is_vulkan or std.mem.findScalar(type, &foreign, T) != null;
}

/// As it is written in Zig, with the public names.
fn text_of(comptime Whole: ?type) []const u8 {
    comptime {
        @setEvalBranchQuota(1_000_000);
        var text: []const u8 = "";
        var end: []const u8 = "";
        var T = Whole orelse return "anytype";
        // Each turn takes off what is around.
        while (true) switch (@typeInfo(T)) {
            .optional => |of| {
                text = text ++ "?";
                T = of.child;
            },
            .array => |of| {
                text = text ++ std.fmt.comptimePrint("[{d}]", .{of.len});
                T = of.child;
            },
            .error_union => |of| {
                text = text ++ errors_of(of.error_set) ++ "!";
                T = of.payload;
            },
            .pointer => |of| {
                const name = @typeName(T);
                if (@typeInfo(of.child) == .@"fn")
                    return text ++ "*const fn " ++ signature_of(of.child);
                const size = std.mem.findPos(u8, name, 0, @typeName(of.child)) orelse return name;
                text = text ++ name[0..size];
                T = of.child;
            },
            .@"struct" => {
                if (is_handler(T) or !@hasDecl(T, "Given") or T.Given == void) break;
                text = text ++ "HandlerOf(";
                end = end ++ ")";
                T = T.Given;
            },
            else => break,
        };
        if (place_of(known, T)) |place| {
            return text ++ known[place].name["gpuzi.".len..] ++ end;
        }
        for (known) |each| if (@hasDecl(each.type, "describe") and is_container(each.type)) {
            const name = each.name["gpuzi.".len..] ++ ")" ++ end;
            if (T == gpuzi.Context(each.type)) return text ++ "Context(" ++ name;
            if (T == gpuzi.Entity(each.type)) return text ++ "Entity(" ++ name;
        };
        if (is_container(T) and !is_foreign(T)) return text ++ unnamed ++ @typeName(T);
        // The compiler numbers what has no name, and any new type anywhere changes the number.
        const name = @typeName(T);
        const has_number = @typeInfo(T) == .@"opaque";
        const size = if (has_number) std.mem.find(u8, name, "__opaque_") else null;
        return text ++ name[0 .. size orelse name.len] ++ end;
    }
}

const unnamed = "UNNAMED ";

/// What a function takes and gives. It ends, because a type has an end.
fn signature_of(comptime Function: type) []const u8 {
    comptime {
        const of = @typeInfo(Function).@"fn";
        var text: []const u8 = "(";
        for (of.param_types, 0..) |Param, index| {
            text = text ++ (if (index > 0) ", " else "") ++ text_of(Param);
        }
        return text ++ ") " ++ text_of(of.return_type);
    }
}

/// Also those that the compiler worked out by itself, because an app that answers to each one
/// notices when there is another.
fn errors_of(comptime Errors: type) []const u8 {
    comptime {
        const name = @typeName(Errors);
        if (name[0] != '@') return name;
        const found = @typeInfo(Errors).error_set.error_names orelse return "anyerror";
        var names: [found.len][]const u8 = undefined;
        for (found, &names) |each, *kept| kept.* = each;
        std.mem.sort([]const u8, &names, {}, is_before);
        var text: []const u8 = "error{";
        for (names, 0..) |each, index| text = text ++ (if (index > 0) "," else "") ++ each;
        return text ++ "}";
    }
}

fn is_before(_: void, a: []const u8, b: []const u8) bool {
    return std.mem.lessThan(u8, a, b);
}

const Writer = std.Io.Writer;

fn write_type(comptime each: Named, writer: *Writer) !void {
    @setEvalBranchQuota(1_000_000);
    const T = each.type;
    const is_closed = comptime std.mem.findScalar(type, &closed, T) != null;
    try writer.print("\n{s}: {t}{s}\n", .{
        each.name,
        std.meta.activeTag(@typeInfo(T)),
        if (is_closed) ", used through its functions" else "",
    });
    const names, const types = comptime fields_of(T);
    inline for (names, types) |name, Field| {
        if (comptime is_hidden(T, name)) continue;
        try writer.print("  {s}: {s}\n", .{ name, comptime text_of(Field) });
    }
    if (@typeInfo(T) == .@"enum") inline for (@typeInfo(T).@"enum".field_names) |name| {
        try writer.print("  .{s}\n", .{name});
    };
    try write_decls(each, writer);
}

fn write_decls(comptime owner: Named, writer: *Writer) !void {
    @setEvalBranchQuota(1_000_000);
    inline for (comptime decls_of(owner.type)) |name| {
        if (comptime is_handler(owner.type)) {
            try writer.print("  {s}\n", .{name});
            continue;
        }
        if (comptime is_hidden(owner.type, name)) continue;
        const Decl = @TypeOf(@field(owner.type, name));
        switch (@typeInfo(Decl)) {
            .@"fn" => try writer.print("  fn {s}{s}\n", .{ name, comptime signature_of(Decl) }),
            .type => {
                const T = @field(owner.type, name);
                const is_root = comptime for (roots) |root| {
                    if (root.type == T) break true;
                } else false;
                if (is_root) continue;
                const full = owner.name ++ "." ++ name;
                const place = comptime place_of(known, T);
                // The others have their own lines.
                if (place != null and comptime std.mem.eql(u8, known[place.?].name, full)) continue;
                try writer.print("  {s} = {s}\n", .{ name, comptime text_of(T) });
            },
            else => try writer.print("  const {s}\n", .{name}),
        }
    }
}

fn write_all(writer: *Writer) !void {
    @setEvalBranchQuota(1_000_000);
    try writer.writeAll("What an app can name. `zig build api` compares it with the code.\n");
    inline for (roots) |root| {
        try writer.print("\n{s}\n", .{root.name});
        try write_decls(root, writer);
    }
    inline for (known) |each| try write_type(each, writer);
}

pub fn main(init: std.process.Init) !void {
    const arena = init.arena.allocator();
    const words = try init.minimal.args.toSlice(arena);
    if (words.len < 2) return error.WrongArguments;
    var ledger_path: ?[]const u8 = null;
    var writes = false;
    var index: usize = 2;
    while (index < words.len) : (index += 1) {
        if (std.mem.eql(u8, words[index], "--write")) {
            writes = true;
        } else if (std.mem.eql(u8, words[index], "--ledger") and index + 1 < words.len) {
            index += 1;
            ledger_path = words[index];
        } else return error.WrongArguments;
    }
    var now: Writer.Allocating = .init(arena);
    try write_all(&now.writer);
    const cwd = std.Io.Dir.cwd();
    if (writes) try cwd.writeFile(init.io, .{ .sub_path = words[1], .data = now.written() });
    const kept = try cwd.readFileAlloc(init.io, words[1], arena, .limited(1 << 20));
    try expect_named(now.written());
    try expect_same(kept, now.written());
    std.debug.print("api: {d} types, as they were written down\n", .{known.len});
    if (ledger_path) |path| try ledger.write(init.io, path, &.{ "api.unchanged", "api.named" });
}

fn expect_named(now: []const u8) !void {
    var lines = std.mem.splitScalar(u8, now, '\n');
    var count: u32 = 0;
    while (lines.next()) |line| if (std.mem.find(u8, line, unnamed) != null) {
        std.debug.print("api: an app cannot name it:{s}\n", .{line});
        count += 1;
    };
    if (count > 0) return error.NotNamed;
}

fn expect_same(kept: []const u8, now: []const u8) !void {
    if (std.mem.eql(u8, kept, now)) return;
    var kept_lines = std.mem.splitScalar(u8, kept, '\n');
    var now_lines = std.mem.splitScalar(u8, now, '\n');
    while (true) {
        const before = kept_lines.next() orelse "(the end)";
        const after = now_lines.next() orelse "(the end)";
        if (std.mem.eql(u8, before, after)) continue;
        std.debug.print("api: it was {s}\napi: and is {s}\n", .{ before, after });
        break;
    }
    std.debug.print("api: if it is on purpose, write it in docs/migrating.md and run " ++
        "`zig build api -- --write`\n", .{});
    return error.InterfaceChanged;
}
