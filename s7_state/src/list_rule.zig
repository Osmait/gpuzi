const std = @import("std");
const framework = @import("framework.zig");
const Record = @import("cases.zig").Record;

const State = struct { matches: framework.Handle, selected: ?u32 = null };

/// Declared as data of the app: it has its own memory, and the view keeps only a handle.
const Matches = std.ArrayList(u32);

pub const List = struct {
    allocator: std.mem.Allocator,
    records: []const Record,
    matches: framework.Pool(Matches),
    view: framework.View(State),

    pub fn init(allocator: std.mem.Allocator, records: []const Record) !List {
        var matches: framework.Pool(Matches) = try .init(allocator, 1);
        errdefer matches.deinit(allocator);
        const handle = try matches.create(try .initCapacity(allocator, records.len));
        return .{
            .allocator = allocator,
            .records = records,
            .matches = matches,
            .view = .{ .state = .{ .matches = handle } },
        };
    }

    pub fn deinit(list: *List) void {
        list.rows().deinit(list.allocator);
        list.matches.deinit(list.allocator);
    }

    fn rows(list: *const List) *Matches {
        return list.matches.get(list.view.state.matches).?;
    }

    pub fn filter(list: *List, query: []const u8) !void {
        list.rows().clearRetainingCapacity();
        for (list.records, 0..) |record, index| {
            if (std.mem.indexOf(u8, record.name, query) == null) continue;
            list.rows().appendAssumeCapacity(@intCast(index));
        }
    }

    pub fn count(list: *const List) usize {
        return list.rows().items.len;
    }

    pub fn select(list: *List, row: u32) void {
        list.view.state.selected = list.rows().items[row];
    }

    pub fn selected(list: *const List) ?*const Record {
        return &list.records[list.view.state.selected orelse return null];
    }

    /// Null when the filter hides the selected record.
    pub fn selected_row(list: *const List) ?usize {
        const index = list.view.state.selected orelse return null;
        return std.mem.indexOfScalar(u32, list.rows().items, index);
    }
};
