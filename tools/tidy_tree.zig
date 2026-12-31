//! Rules that need to see the repository as a whole.

const std = @import("std");
const registry = @import("registry.zig");
const source_rules = @import("tidy_source.zig");
const tidy = @import("tidy.zig");
const File = tidy.File;
const Report = tidy.Report;

/// The closed list of PLAN.md, section 4. Adding to it needs a decision record.
const packages = [_][]const u8{ "vulkan", "vulkan_headers", "wayland", "freetype", "harfbuzz" };
const libraries = [_][]const u8{
    "fontconfig",     "freetype",       "harfbuzz",  "vulkan",
    "wayland-client", "wayland-cursor", "xkbcommon",
};
/// What wayland-protocols 1.32 has, the oldest one that `docs/guide/start.md` promises. A newer one
/// goes to `src/platform/protocols`, or gpuzi does not build where the package is older.
const protocols = [_][]const u8{
    "stable/viewporter/viewporter.xml",
    "stable/xdg-shell/xdg-shell.xml",
    "staging/cursor-shape/cursor-shape-v1.xml",
    "staging/fractional-scale/fractional-scale-v1.xml",
    "staging/xdg-activation/xdg-activation-v1.xml",
    "unstable/idle-inhibit/idle-inhibit-unstable-v1.xml",
    "unstable/pointer-gestures/pointer-gestures-unstable-v1.xml",
    "unstable/primary-selection/primary-selection-unstable-v1.xml",
    "unstable/tablet/tablet-unstable-v2.xml",
    "unstable/text-input/text-input-unstable-v3.xml",
    "unstable/xdg-decoration/xdg-decoration-unstable-v1.xml",
    "unstable/xdg-foreign/xdg-foreign-unstable-v2.xml",
    "unstable/xdg-output/xdg-output-unstable-v1.xml",
};
const script_extensions = [_][]const u8{ ".bash", ".fish", ".js", ".pl", ".py", ".sh", ".ts" };
/// The website is the only part that is not in Zig, and nothing else uses it (ADR 0162).
const website = "site/";
pub const nightly = ".github/workflows/nightly.yml";
const commit_size = 40;

pub fn check(
    arena: std.mem.Allocator,
    files: []const File,
    layers: []const registry.Layer,
    report: *Report,
) !void {
    var decisions: u32 = 0;
    for (files) |file| {
        const basename = std.fs.path.basename(file.path);
        for (script_extensions) |extension| {
            if (!std.mem.endsWith(u8, basename, extension)) continue;
            if (std.mem.startsWith(u8, file.path, website)) continue;
            report.add(.script_language, file.path, 1, "tools are written in Zig");
        }
        if (std.mem.endsWith(u8, basename, ".zig")) {
            const stem = basename[0 .. basename.len - ".zig".len];
            if (!source_rules.is_snake_case(stem)) {
                report.add(.file_name, file.path, 1, "files use snake_case");
            }
            if (!is_used(files, file)) {
                report.add(.dead_file, file.path, 1, "nothing imports it, so nothing checks it");
            }
            check_libraries(file, report);
            check_protocols(file, report);
        }
        if (layer_of(file.path)) |name| check_layer(file, name, layers, report);
        if (std.mem.startsWith(u8, file.path, "docs/adr/")) {
            decisions += 1;
            check_decision(file, decisions, report);
        }
        if (std.mem.startsWith(u8, file.path, ".github/workflows/")) check_workflow(file, report);
        if (std.mem.eql(u8, file.path, nightly)) check_nightly(file, report);
        if (std.mem.eql(u8, file.path, "build.zig.zon")) try check_packages(arena, file, report);
        if (std.mem.endsWith(u8, basename, ".md")) try check_links(arena, file, files, report);
    }
}

/// A link to a file or a folder of the repository. The ones to other places need the network, and
/// what is after `#` is not looked at.
fn check_links(
    arena: std.mem.Allocator,
    document: File,
    files: []const File,
    report: *Report,
) !void {
    const folder = std.fs.path.dirname(document.path) orelse ".";
    var rest: []const u8 = document.text;
    while (std.mem.indexOf(u8, rest, "](")) |start| {
        rest = rest[start + 2 ..];
        const end = std.mem.indexOfAny(u8, rest, ")\n") orelse return;
        const target = std.mem.sliceTo(rest[0..end], '#');
        if (rest[end] != ')' or target.len == 0) continue;
        if (std.mem.indexOfScalar(u8, target, ':') != null) continue;
        const path = try std.fs.path.resolvePosix(arena, &.{ folder, target });
        if (is_there(path, files)) continue;
        const offset = @intFromPtr(rest.ptr) - @intFromPtr(document.text.ptr);
        const line = 1 + std.mem.countScalar(u8, document.text[0..offset], '\n');
        report.add(.broken_link, document.path, line, "it goes to a file that is not there");
    }
}

fn is_there(path: []const u8, files: []const File) bool {
    if (std.mem.eql(u8, path, ".")) return true;
    for (files) |file| {
        if (!std.mem.startsWith(u8, file.path, path)) continue;
        if (file.path.len == path.len or file.path[path.len] == '/') return true;
    }
    return false;
}

/// `core` for `src/core/anything.zig`, null outside a directory of `src`.
pub fn layer_of(path: []const u8) ?[]const u8 {
    const prefix = "src/";
    if (!std.mem.startsWith(u8, path, prefix)) return null;
    const rest = path[prefix.len..];
    const end = std.mem.indexOfScalar(u8, rest, '/') orelse return null;
    return rest[0..end];
}

fn check_layer(
    file: File,
    name: []const u8,
    layers: []const registry.Layer,
    report: *Report,
) void {
    if (std.mem.eql(u8, name, "simulator")) return;
    for (layers) |layer| {
        if (std.mem.eql(u8, layer.name, name) and layer.implemented) return;
    }
    const note = "its directory is not marked as implemented in plan/layers.zon";
    report.add(.unknown_layer, file.path, 1, note);
}

/// The program that builds: `build.zig` and the files of `build`.
fn is_build(path: []const u8) bool {
    return std.mem.eql(u8, path, "build.zig") or std.mem.startsWith(u8, path, "build/");
}

/// Roots are named by the build; anything else must be imported by a neighbor.
fn is_used(files: []const File, file: File) bool {
    const basename = std.fs.path.basename(file.path);
    for (files) |other| {
        if (is_build(other.path) and std.mem.indexOf(u8, other.text, basename) != null) return true;
    }
    if (is_build(file.path)) return true;
    if (is_tool(files, file.path)) return true;
    if (std.mem.startsWith(u8, file.path, "tests/external_consumer/")) return true;
    const directory = std.fs.path.dirname(file.path) orelse "";
    // A layer's root is `src/<layer>/<layer>.zig`, which the build derives from the table.
    if (layer_of(file.path)) |name| {
        const stem = basename[0 .. basename.len - ".zig".len];
        if (std.mem.eql(u8, stem, name)) return true;
    }
    for (files) |other| {
        if (!std.mem.endsWith(u8, other.path, ".zig")) continue;
        if (std.mem.eql(u8, other.path, file.path)) continue;
        if (!std.mem.startsWith(u8, directory, std.fs.path.dirname(other.path) orelse "")) continue;
        if (imports(other.text, basename)) return true;
    }
    return false;
}

/// The build names a program in `tools` without its extension.
fn is_tool(files: []const File, path: []const u8) bool {
    const prefix = "tools/";
    if (!std.mem.startsWith(u8, path, prefix)) return false;
    const name = path[prefix.len .. path.len - ".zig".len];
    for (files) |file| {
        if (!is_build(file.path)) continue;
        var strings = std.mem.splitScalar(u8, file.text, '"');
        while (strings.next()) |string| if (std.mem.eql(u8, string, name)) return true;
    }
    return false;
}

fn imports(text: []const u8, basename: []const u8) bool {
    const call = "@import(\"";
    var rest = text;
    while (std.mem.indexOf(u8, rest, call)) |at| {
        rest = rest[at + call.len ..];
        const end = std.mem.indexOfScalar(u8, rest, '"') orelse return false;
        if (std.mem.eql(u8, std.fs.path.basename(rest[0..end]), basename)) return true;
        rest = rest[end..];
    }
    return false;
}

fn check_libraries(file: File, report: *Report) void {
    const call = "linkSystemLibrary(\"";
    // The samples and this very file spell the call inside strings.
    if (!is_build(file.path)) return;
    var rest: []const u8 = file.text;
    while (std.mem.indexOf(u8, rest, call)) |at| {
        rest = rest[at + call.len ..];
        const end = std.mem.indexOfScalar(u8, rest, '"') orelse return;
        if (!contains(&libraries, rest[0..end])) {
            report.add(.dependency_allowlist, file.path, 1, rest[0..end]);
        }
        rest = rest[end..];
    }
}

/// Looks at the paths and not at the call, because a path may be in a constant.
fn check_protocols(file: File, report: *Report) void {
    if (!is_build(file.path)) return;
    var strings = std.mem.splitScalar(u8, file.text, '"');
    while (strings.next()) |string| {
        if (!std.mem.endsWith(u8, string, ".xml")) continue;
        const is_of_system = for ([_][]const u8{ "stable/", "staging/", "unstable/" }) |folder| {
            if (std.mem.startsWith(u8, string, folder)) break true;
        } else false;
        if (!is_of_system or contains(&protocols, string)) continue;
        report.add(.dependency_allowlist, file.path, 1, string);
    }
}

fn check_packages(arena: std.mem.Allocator, file: File, report: *Report) !void {
    const tree = try std.zig.Ast.parse(arena, file.text, .{ .mode = .zon });
    if (tree.errors.len > 0) return error.ManifestDoesNotParse;
    const generated = try std.zig.ZonGen.generate(arena, tree, .{});
    const zoir = &generated;
    const root = std.zig.Zoir.Node.Index.root.get(zoir);
    if (root != .struct_literal) return error.ManifestIsNotAStruct;
    for (root.struct_literal.names, 0..) |field, index| {
        if (!std.mem.eql(u8, field.get(zoir), "dependencies")) continue;
        const list = root.struct_literal.vals.at(@intCast(index)).get(zoir);
        if (list != .struct_literal) continue;
        for (list.struct_literal.names, 0..) |name, position| {
            if (!contains(&packages, name.get(zoir))) {
                report.add(.dependency_allowlist, file.path, 1, name.get(zoir));
            }
            const package = list.struct_literal.vals.at(@intCast(position)).get(zoir);
            const pinned = package == .struct_literal and for (package.struct_literal.names) |key| {
                if (std.mem.eql(u8, key.get(zoir), "hash")) break true;
            } else false;
            if (!pinned) report.add(.dependency_allowlist, file.path, 1, "has no `.hash`");
        }
    }
}

fn check_decision(file: File, number: u32, report: *Report) void {
    const basename = std.fs.path.basename(file.path);
    const digits = basename[0..@min(4, basename.len)];
    const found = std.fmt.parseInt(u32, digits, 10) catch 0;
    if (found != number) {
        report.add(.decision_record, file.path, 1, "numbers have no gaps and no repeats");
    }
    for ([_][]const u8{ "\nStatus: ", "\nCloses: ", "\n## Decision", "\n## Why" }) |part| {
        if (std.mem.indexOf(u8, file.text, part) != null) continue;
        report.add(.decision_record, file.path, 1, part[1..]);
    }
}

fn check_workflow(file: File, report: *Report) void {
    if (std.mem.indexOf(u8, file.text, "\npermissions:\n  contents: read\n") == null) {
        report.add(.workflow_pinned, file.path, 1, "must start from `contents: read`");
    }
    var lines = std.mem.splitScalar(u8, file.text, '\n');
    var number: u32 = 0;
    while (lines.next()) |line| {
        number += 1;
        const key = "uses: ";
        const at = std.mem.indexOf(u8, line, key) orelse continue;
        const action = line[at + key.len ..];
        const separator = std.mem.indexOfScalar(u8, action, '@') orelse action.len;
        const version = action[@min(separator + 1, action.len)..];
        const pinned = version.len >= commit_size and for (version[0..commit_size]) |byte| {
            if (!std.ascii.isHex(byte)) break false;
        } else true;
        if (pinned) continue;
        report.add(.workflow_pinned, file.path, number, "pin the action to a full commit");
    }
}

/// More of them do not end in the time of the run, and then the last systems never get a new one.
const nightly_seeds_max = 50_000;

/// Seeds that repeat would try every night what is already known to pass.
fn check_nightly(file: File, report: *Report) void {
    const parts = [_][]const u8{
        "\n  schedule:\n    - cron: \"",
        "run: zig build simulate -- run --seed \"${GITHUB_RUN_ID}000000\" --seeds ",
    };
    for (parts) |part| {
        if (std.mem.indexOf(u8, file.text, part) != null) continue;
        report.add(.nightly_seeds, file.path, 1, "must simulate on a schedule, with new seeds");
        return;
    }
    const start = std.mem.indexOf(u8, file.text, parts[1]).? + parts[1].len;
    var words = std.mem.tokenizeAny(u8, file.text[start..], " \n");
    const count = std.fmt.parseInt(u32, words.next() orelse "", 10) catch 0;
    const has_processes = std.mem.eql(u8, words.next() orelse "", "--processes");
    if (count > 0 and count <= nightly_seeds_max and has_processes) return;
    report.add(.nightly_seeds, file.path, 1, "must end in its time: fewer seeds, in `--processes`");
}

fn contains(list: []const []const u8, text: []const u8) bool {
    for (list) |item| if (std.mem.eql(u8, item, text)) return true;
    return false;
}
