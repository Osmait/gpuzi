const std = @import("std");
const Field = @import("cases.zig").Field;

/// Data with its own memory. It says how to save itself, so it can also be restored.
const Texts = struct {
    fields: [3][]const u8 = @splat(""),

    fn snapshot(texts: Texts, allocator: std.mem.Allocator) !Texts {
        var copy: Texts = .{};
        errdefer copy.deinit(allocator);
        for (texts.fields, &copy.fields) |source, *target| {
            target.* = try allocator.dupe(u8, source);
        }
        return copy;
    }

    fn deinit(texts: Texts, allocator: std.mem.Allocator) void {
        for (texts.fields) |bytes| allocator.free(bytes);
    }
};

pub const Form = struct {
    allocator: std.mem.Allocator,
    texts: Texts = .{},
    saved: ?Texts = null,

    pub fn init(allocator: std.mem.Allocator, _: u32) !Form {
        return .{ .allocator = allocator };
    }

    pub fn deinit(form: *Form, allocator: std.mem.Allocator) void {
        form.texts.deinit(allocator);
        if (form.saved) |saved| saved.deinit(allocator);
    }

    pub fn edit(form: *Form, field: Field, bytes: []const u8) !void {
        const copy = try form.allocator.dupe(u8, bytes);
        const target = &form.texts.fields[@backingInt(field)];
        form.allocator.free(target.*);
        target.* = copy;
    }

    pub fn text(form: *const Form, field: Field) []const u8 {
        return form.texts.fields[@backingInt(field)];
    }

    pub fn problem(form: *const Form) ?Field {
        if (form.text(.name).len == 0) return .name;
        if (std.mem.indexOfScalar(u8, form.text(.email), '@') == null) return .email;
        return null;
    }

    pub fn save(form: *Form) !void {
        const copy = try form.texts.snapshot(form.allocator);
        if (form.saved) |saved| saved.deinit(form.allocator);
        form.saved = copy;
    }

    pub fn restore(form: *Form) !void {
        const copy = try (form.saved orelse return).snapshot(form.allocator);
        form.texts.deinit(form.allocator);
        form.texts = copy;
    }
};
