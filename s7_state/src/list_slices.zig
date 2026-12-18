const std = @import("std");
const Record = @import("cases.zig").Record;

pub const List = struct {
    allocator: std.mem.Allocator,
    records: []const Record,
    matches: std.ArrayList(*const Record),
    chosen: ?*const Record = null,

    pub fn init(allocator: std.mem.Allocator, records: []const Record) !List {
        return .{
            .allocator = allocator,
            .records = records,
            .matches = try .initCapacity(allocator, records.len),
        };
    }

    pub fn deinit(list: *List) void {
        list.matches.deinit(list.allocator);
    }

    pub fn filter(list: *List, query: []const u8) !void {
        list.matches.clearRetainingCapacity();
        for (list.records) |*record| {
            if (std.mem.indexOf(u8, record.name, query) == null) continue;
            list.matches.appendAssumeCapacity(record);
        }
    }

    pub fn count(list: *const List) usize {
        return list.matches.items.len;
    }

    pub fn select(list: *List, row: u32) void {
        list.chosen = list.matches.items[row];
    }

    pub fn selected(list: *const List) ?*const Record {
        return list.chosen;
    }

    /// Null when the filter hides the selected record.
    pub fn selected_row(list: *const List) ?usize {
        const record = list.chosen orelse return null;
        return std.mem.indexOfScalar(*const Record, list.matches.items, record);
    }
};
