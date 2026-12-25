//! An app that runs only once. A second start gives what it was asked to open to the first one, and
//! ends.

const std = @import("std");
const gpuzi = @import("gpuzi");

const theme: gpuzi.Theme = .{};

const Page = struct {
    const Context = gpuzi.Context(Page);

    state: struct {
        /// The last one.
        link: [512]u8 = @splat(0),
        link_size: u32 = 0,
    } = .{},

    /// What this process was asked to open, and later what the others were.
    pub fn take_links(page: *Page, context: *Context) void {
        const state = &page.state;
        // There are none when somebody started the app again only to see it.
        var links = context.told_links();
        while (links.next()) |given| {
            const link = switch (given) {
                .file, .link => |text| text,
            };
            if (link.len > state.link.len) continue;
            @memcpy(state.link[0..link.len], link);
            state.link_size = @intCast(link.len);
            context.notify();
        }
    }

    pub fn describe(page: *const Page, _: *const Context, builder: *gpuzi.Builder) !void {
        const link = page.state.link[0..page.state.link_size];
        try builder.open(.{ .style = .{ .grow = 1, .padding = .all(24) } });
        try builder.leaf(.{ .text = .{
            .bytes = if (link.len > 0) link else "Nothing open",
            .style = theme.text,
        } });
        builder.close();
    }
};

const options: gpuzi.Ui.Options = .{
    .entities = &.{.of(Page, 1)},
    // The process that is first has this `id` as its name on the bus.
    .sources = .{ .desktop = .{ .name = "Notes", .id = "org.example.notes" } },
};

fn start(ui: *gpuzi.Ui) !void {
    const page = try ui.create(Page, .{});
    ui.show(page);
    ui.hear_links(page.on(.take_links));
}

pub fn main(init: std.process.Init) !void {
    const arguments = try init.minimal.args.toSlice(init.arena.allocator());
    var ui: gpuzi.Ui = try .init(init.gpa, options);
    defer ui.deinit(init.gpa);
    // Before anything is opened. The other process has them, and its window comes to the front.
    if (try ui.give_to_first(arguments[1..])) return;
    try start(&ui);
    var app: gpuzi.App = undefined;
    try app.init(init.gpa, .{ .title = "Notes", .app_id = "org.example.notes" }, ui.view());
    defer app.deinit();
    try app.run();
}

test "what another process was asked to open is shown here" {
    const gpa = std.testing.allocator;
    var scripted = options;
    // There is no desktop here: what one would say is in the script.
    scripted.sources.is_scripted = true;
    var ui: gpuzi.Ui = try .init(gpa, scripted);
    defer ui.deinit(gpa);
    try std.testing.expect(!try ui.give_to_first(&.{}));
    try start(&ui);
    var person: gpuzi.testing.Person = try .init(gpa, &ui);
    defer person.deinit();
    try std.testing.expect(person.sees("Nothing open"));
    try person.hears(.{ .desktop = .{ .links = "notes://one\x00" } });
    try std.testing.expect(person.sees("notes://one"));
    // It was started again only to see it.
    try person.hears(.{ .desktop = .{ .links = "" } });
    try std.testing.expect(person.sees("notes://one"));
}
