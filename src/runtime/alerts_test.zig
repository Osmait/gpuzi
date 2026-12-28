//! What is said of a page whose alert and whose status change.

const std = @import("std");
const core = @import("core");
const stdx = @import("stdx");
const Alerts = @import("alerts.zig").Alerts;
const HeadlessApp = @import("headless_app.zig").HeadlessApp;
const Ui = @import("ui.zig").Ui;
const expect = std.testing.expect;
const expect_equal = std.testing.expectEqual;

const Page = struct {
    state: struct { status: Words = .none, alert: Words = .none } = .{},

    const Words = enum(u8) { none, saved, full };

    pub fn show(page: *Page, context: *core.Context(Page), shown: u16) void {
        const status: u8 = @truncate(shown);
        const alert: u8 = @intCast(shown >> 8);
        page.state = .{ .status = @fromBackingInt(status), .alert = @fromBackingInt(alert) };
        context.notify();
    }

    pub fn describe(page: *const Page, _: *const core.Context(Page), builder: *core.Builder) !void {
        try builder.open(.{ .style = .{ .grow = 1 } });
        try add(builder, .status, page.state.status);
        try add(builder, .alert, page.state.alert);
        builder.close();
    }

    fn add(builder: *core.Builder, role: core.Role, words: Words) !void {
        try builder.leaf(.{ .style = .{ .grow = 1 } });
        try builder.say(.{ .role = role, .name = switch (words) {
            .none => "",
            .saved => "Saved",
            .full => "The disk is full",
        } });
    }
};

const Case = struct {
    ui: Ui,
    app: HeadlessApp,
    page: core.Entity(Page),
    alerts: Alerts = .{},
    room: [Alerts.text_max]u8 = undefined,
    found: [Alerts.things_max]Alerts.Alert = undefined,

    fn init() !Case {
        const allocator = std.testing.allocator;
        var ui: Ui = try .init(allocator, .{ .entities = &.{.of(Page, 1)} });
        errdefer ui.deinit(allocator);
        const page = try ui.store.create(Page, .{});
        ui.show(page);
        return .{ .ui = ui, .app = try .init(allocator, .{}), .page = page };
    }

    fn deinit(case: *Case) void {
        case.app.deinit(std.testing.allocator);
        case.ui.deinit(std.testing.allocator);
    }

    fn shows(case: *Case, status: Page.Words, alert: Page.Words) ![]const Alerts.Alert {
        const shown = @as(u16, @backingInt(alert)) << 8 | @backingInt(status);
        _ = case.ui.store.dispatch(case.page.on_with(.show, shown));
        const start_ns = case.app.queue.time_last_ns + std.time.ns_per_s;
        try case.app.run(case.ui.view(), &.{
            .{ .time_ns = start_ns },
            .{ .time_ns = start_ns + 1 },
            .{ .time_ns = start_ns + 2 },
        });
        const reading = case.ui.read(.main).?;
        return case.alerts.news(&reading, .main, &case.found);
    }
};

test "alerts: what is new is said once, and not what the window opened with" {
    var case: Case = try .init();
    defer case.deinit();
    try expect_equal(0, (try case.shows(.saved, .none)).len);
    try expect_equal(0, (try case.shows(.saved, .none)).len);
    const full = try case.shows(.saved, .full);
    try expect_equal(1, full.len);
    try expect(full[0].is_urgent);
    const reading = case.ui.read(.main).?;
    const text = full[0].text(&reading, &case.room);
    try std.testing.expectEqualStrings("The disk is full", text);
    try expect_equal(0, (try case.shows(.saved, .full)).len);
    // Nothing to say is no news, and the same words are news again after it.
    try expect_equal(0, (try case.shows(.none, .none)).len);
    const both = try case.shows(.saved, .saved);
    try expect_equal(2, both.len);
    try expect(both[0].is_urgent and !both[1].is_urgent);
    // The next window in its place opens with what it shows.
    case.alerts.forget(.main);
    try expect(!case.alerts.knows(.main));
    try expect_equal(0, (try case.shows(.full, .full)).len);
}

/// A form that shows what is wrong under each of its fields.
const Form = struct {
    const Context = core.Context(Form);
    const errors = [_][]const u8{ "Write a name", "Write an email", "Too long", "Too short" };
    const Shown = packed struct(u16) {
        wrong: u4 = 0,
        /// The places are there also with nothing to say.
        has_places: bool = false,
        /// Below what is seen.
        is_away: bool = false,
        /// All of them say the same.
        is_same: bool = false,
        _: u9 = 0,
    };

    state: struct { shown: Shown = .{} } = .{},

    pub fn show(form: *Form, context: *Context, shown: u16) void {
        form.state.shown = @bitCast(shown);
        context.notify();
    }

    pub fn describe(form: *const Form, _: *const Context, builder: *core.Builder) !void {
        const shown = form.state.shown;
        try builder.open(.{ .style = .{ .grow = 1 } });
        try builder.leaf(.{ .style = .{
            .height = .{ .points = if (shown.is_away) 10_000 else 0 },
            .shrink = 0,
        } });
        for (errors, 0..) |words, field| {
            const is_wrong = shown.wrong >> @intCast(field) & 1 != 0;
            if (!is_wrong and !shown.has_places) continue;
            const said = if (!is_wrong) "" else if (shown.is_same) errors[0] else words;
            try builder.leaf(.{ .style = .{ .height = .{ .points = 10 }, .shrink = 0 } });
            try builder.say(.{ .role = .alert, .name = said });
        }
        builder.close();
    }
};

const FormCase = struct {
    ui: Ui,
    app: HeadlessApp,
    form: core.Entity(Form),
    alerts: Alerts = .{},

    fn init() !FormCase {
        const allocator = std.testing.allocator;
        var ui: Ui = try .init(allocator, .{ .entities = &.{.of(Form, 1)}, .fonts = null });
        errdefer ui.deinit(allocator);
        const form = try ui.store.create(Form, .{});
        ui.show(form);
        return .{ .ui = ui, .app = try .init(allocator, .{}), .form = form };
    }

    fn deinit(case: *FormCase) void {
        case.app.deinit(std.testing.allocator);
        case.ui.deinit(std.testing.allocator);
    }

    /// What has to be said when the form is like this, in the order of the fields.
    fn expect_said(case: *FormCase, shown: Form.Shown, wanted: []const []const u8) !void {
        errdefer std.debug.print("{any}\n", .{shown});
        _ = case.ui.store.dispatch(case.form.on_with(.show, @as(u16, @bitCast(shown))));
        const start_ns = case.app.queue.time_last_ns + std.time.ns_per_s;
        try case.app.run(case.ui.view(), &.{
            .{ .time_ns = start_ns },
            .{ .time_ns = start_ns + 1 },
        });
        const reading = case.ui.read(.main).?;
        var found: [Alerts.things_max]Alerts.Alert = undefined;
        const news = case.alerts.news(&reading, .main, &found);
        try expect_equal(wanted.len, news.len);
        for (wanted, news) |words, *alert| {
            var room: [Alerts.text_max]u8 = undefined;
            try std.testing.expectEqualStrings(words, alert.text(&reading, &room));
        }
    }
};

test "alerts: each field of a form says what is wrong with it, once, whatever the others do" {
    var prng: stdx.Prng = .init(478);
    for ([_]bool{ false, true }) |has_places| {
        var case: FormCase = try .init();
        defer case.deinit();
        var before: u4 = @intCast(prng.below(16));
        try case.expect_said(.{ .wrong = before, .has_places = has_places }, &.{});
        for (0..100) |_| {
            const wrong: u4 = @intCast(prng.below(16));
            var wanted: [Form.errors.len][]const u8 = undefined;
            var count: usize = 0;
            for (Form.errors, 0..) |words, field| {
                if ((wrong & ~before) >> @intCast(field) & 1 == 0) continue;
                wanted[count] = words;
                count += 1;
            }
            const shown: Form.Shown = .{ .wrong = wrong, .has_places = has_places };
            try case.expect_said(shown, wanted[0..count]);
            before = wrong;
        }
    }
}

test "alerts: the same words are said for each field that is wrong" {
    const same = Form.errors[0];
    for ([_]bool{ false, true }) |has_places| {
        var case: FormCase = try .init();
        defer case.deinit();
        const nothing: Form.Shown = .{ .has_places = has_places, .is_same = true };
        try case.expect_said(nothing, &.{});
        var shown = nothing;
        shown.wrong = 0b0010;
        try case.expect_said(shown, &.{same});
        shown.wrong = 0b1010;
        try case.expect_said(shown, &.{same});
        shown.wrong = 0b1000;
        try case.expect_said(shown, &.{});
        // One is right and another one is wrong at once, which only the places can tell.
        shown.wrong = 0b0001;
        try case.expect_said(shown, if (has_places) &.{same} else &.{});
    }
}

test "alerts: what changes out of sight is said when it is seen, and what did not change is not" {
    var case: FormCase = try .init();
    defer case.deinit();
    // It opens with one that nobody sees.
    try case.expect_said(.{ .wrong = 0b0001, .is_away = true }, &.{});
    try case.expect_said(.{ .wrong = 0b0001 }, &.{});
    try case.expect_said(.{ .wrong = 0b0001, .is_away = true }, &.{});
    try case.expect_said(.{ .wrong = 0b0011, .is_away = true }, &.{});
    try case.expect_said(.{ .wrong = 0b0011 }, &.{"Write an email"});
    try case.expect_said(.{ .wrong = 0b0011, .is_away = true }, &.{});
    try case.expect_said(.{ .wrong = 0b0011 }, &.{});
}
