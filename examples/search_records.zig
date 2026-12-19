//! Records made from a few words, always the same. Three thousand different names without a file.

const std = @import("std");

const verbs = [_][]const u8{
    "Open", "Review", "Archive", "Share", "Rename", "Export", "Print", "Compare", "Restore", "Sign",
};
const subjects = [_][]const u8{
    "invoice", "contract", "blueprint",  "recipe", "playlist", "itinerary",
    "menú",
    "báo cáo",
    "résumé",
    "rapport", "schedule", "manuscript",
};
const places = [_][]const u8{
    "Atlas",  "Baltic", "Cairo",  "Danube",  "Everest", "Fuji",   "Ganges", "Hanoi",
    "Iguazú",
    "Jaipur", "Kyoto",  "Lisbon", "Mekong",  "Nairobi", "Oslo",   "Porto",  "Quito",
    "Rhine",  "Sahara", "Tikal",  "Uppsala", "Volga",   "Warsaw", "Xi'an",  "Yukon",
};
const kinds = [_][]const u8{ "Document", "Folder", "Link", "Note" };

const count = verbs.len * subjects.len * places.len;
const name_size_max = 40;

pub const Records = struct {
    names: [count][name_size_max]u8,
    sizes: [count]u8,

    pub fn init() Records {
        var records: Records = undefined;
        for (0..count) |index| {
            // Neighbours look different, as in a real list.
            const mixed = index * 1_357 % count;
            const name_bytes = std.fmt.bufPrint(&records.names[index], "{s} {s} {s}", .{
                verbs[mixed % verbs.len],
                subjects[mixed / verbs.len % subjects.len],
                places[mixed / verbs.len / subjects.len],
            }) catch unreachable;
            records.sizes[index] = @intCast(name_bytes.len);
        }
        return records;
    }

    pub fn name(records: *const Records, record: u32) []const u8 {
        return records.names[record][0..records.sizes[record]];
    }

    pub fn kind(_: *const Records, record: u32) []const u8 {
        return kinds[record * 7 % kinds.len];
    }

    /// Every word that is wanted is somewhere in the name, in any order. Capital letters are the
    /// same as small ones, without the ones that have marks.
    pub fn matches(records: *const Records, record: u32, wanted: []const u8) bool {
        var words = std.mem.tokenizeScalar(u8, wanted, ' ');
        while (words.next()) |word| {
            if (std.ascii.findIgnoreCase(records.name(record), word) == null) return false;
        }
        return true;
    }
};
