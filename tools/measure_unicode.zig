//! How long the rules of Unicode take with the load of docs/budgets/phase-3.md: a window full of
//! small text, 60 lines of 240 characters. Each line is a paragraph.
//!
//! It only prints. What it says about one computer goes to the budget by hand.

const std = @import("std");
const platform = @import("platform");
const text = @import("text");

const lines_count = 60;
const columns_count = 240;
const bytes_max = 4 * columns_count;
const samples_count = 2_000;

const Rule = enum { directions, line_breaks, graphemes, words, scripts, emoji, all };

/// Each one is repeated until the line is full.
const samples = [_]struct { name: []const u8, text: []const u8 }{
    .{ .name = "English", .text = "The quick brown fox (12.5 kg) jumps over the dog's back. " },
    .{ .name = "Arabic", .text = "السلام عليكم (GPU 123) ورحمة الله وبركاته، " },
    .{ .name = "Hindi", .text = "क्षत्रिय नमस्ते दुनिया । " },
    .{ .name = "Japanese", .text = "「漢字」とカタカナの文章です。ABC " },
    .{ .name = "emoji", .text = "👩‍👩‍👧‍👦🏴‍☠️🇩🇴👋🏽❤️ " },
};

const Page = struct {
    bytes: [bytes_max]u8 = undefined,
    size: u32 = 0,

    fn fill(page: *Page, sample: []const u8) void {
        var count: u32 = 0;
        while (count < columns_count) {
            var reader: text.Utf8 = .init(sample);
            while (reader.next()) |character| {
                if (count == columns_count) break;
                const bytes = sample[character.offset..][0..character.size];
                @memcpy(page.bytes[page.size..][0..bytes.len], bytes);
                page.size += character.size;
                count += 1;
            }
        }
    }
};

/// Something that depends on every result, so that no work is left out.
fn apply(rule: Rule, bidi: *text.Bidi, bytes: []const u8) !u64 {
    var sum: u64 = 0;
    if (rule == .directions or rule == .all) {
        const paragraph = try bidi.analyze(bytes, .automatic);
        var runs: [columns_count]text.Run = undefined;
        for (try bidi.visual_runs(0, paragraph.size, &runs)) |run| sum += run.offset;
    }
    if (rule == .line_breaks or rule == .all) {
        var breaks: text.LineBreaks = .init(bytes);
        while (breaks.next()) |each| sum += each.offset;
    }
    if (rule == .graphemes or rule == .emoji or rule == .all) {
        var graphemes: text.Graphemes = .init(bytes);
        while (graphemes.next()) |each| {
            sum += each.size;
            if (rule == .graphemes) continue;
            sum += @intFromBool(text.is_emoji(bytes[each.offset..][0..each.size]));
        }
    }
    if (rule == .words) {
        var words: text.Words = .init(bytes);
        while (words.next()) |each| sum += each.size;
    }
    if (rule == .scripts or rule == .all) {
        var scripts: text.Scripts = .init(bytes);
        while (scripts.next()) |each| sum += each.tag();
    }
    return sum;
}

pub fn main(init: std.process.Init) !void {
    var bidi: text.Bidi = try .init(init.gpa, columns_count);
    defer bidi.deinit(init.gpa);
    var storage: [samples_count]u64 = undefined;
    var total: u64 = 0;
    std.debug.print("{d} characters. `all` is what a new label needs, so without words.\n", .{
        lines_count * columns_count,
    });
    for (samples) |sample| {
        var page: Page = .{};
        page.fill(sample.text);
        for (std.enums.values(Rule)) |rule| {
            for (&storage) |*time| {
                const begin_ns = platform.now_ns();
                for (0..lines_count) |_| {
                    total +%= try apply(rule, &bidi, page.bytes[0..page.size]);
                }
                time.* = platform.now_ns() - begin_ns;
            }
            std.mem.sort(u64, &storage, {}, std.sort.asc(u64));
            std.debug.print("{s}, {t}: fastest {d} p50 {d} p99 {d} ns\n", .{
                sample.name,
                rule,
                storage[0],
                storage[samples_count / 2],
                storage[samples_count * 99 / 100],
            });
        }
    }
    std.debug.print("{x}\n", .{total});
}
