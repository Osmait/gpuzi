const std = @import("std");
const framework = @import("framework.zig");
const Record = @import("cases.zig").Record;

pub const List = struct {
    allocator: std.mem.Allocator,
    records: []const Record,
    matches: std.ArrayList(u32),
    view: framework.View(struct { selected: ?u32 = null }) = .{ .state = .{} },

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
        for (list.records, 0..) |record, index| {
            if (std.mem.indexOf(u8, record.name, query) == null) continue;
            list.matches.appendAssumeCapacity(@intCast(index));
        }
    }

    pub fn count(list: *const List) usize {
        return list.matches.items.len;
    }

    pub fn select(list: *List, row: u32) void {
        list.view.state.selected = list.matches.items[row];
    }

    pub fn selected(list: *const List) ?*const Record {
        return &list.records[list.view.state.selected orelse return null];
    }

    /// Null when the filter hides the selected record.
    pub fn selected_row(list: *const List) ?usize {
        const index = list.view.state.selected orelse return null;
        return std.mem.indexOfScalar(u32, list.matches.items, index);
    }
};
