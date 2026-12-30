//! Drives `core.Frame` against an app that edits its views at random, with pools that are often too
//! small and a compositor that shows frames late or never.
//!
//! Every frame is compared with the picture that the model draws from nothing, and with another
//! `core.Frame` that builds everything again. The second one is what P6 promises. It shares its
//! code with what it checks and would repeat its mistakes, so the first one is what we trust.

const std = @import("std");
const core = @import("core");
const layout = @import("layout");
const scene = @import("scene");
const stdx = @import("stdx");
const checks_zig = @import("frame_checks.zig");
const model_zig = @import("frame_model.zig");
const simulation = @import("simulation.zig");
const Edit = model_zig.Edit;
const Model = model_zig.Model;
const Picture = model_zig.Picture;
const assert = stdx.assert;
const entities_max = model_zig.entities_max;

/// Enough for anything the model can hold.
const limits_ample: core.FrameLimits = .{
    .nodes = model_zig.nodes_max,
    .views = entities_max,
    .view_depth = entities_max,
    .entities = entities_max,
    .descriptions = model_zig.nodes_max,
    .text_size = model_zig.nodes_max * 32,
    .texts = model_zig.nodes_max,
    .glyphs = model_zig.nodes_max * 32,
    .text_parts = model_zig.nodes_max * model_zig.parts_max,
    .keys = model_zig.nodes_max,
    .paints = model_zig.nodes_max,
    .grids = model_zig.nodes_max,
    .drawings = model_zig.nodes_max,
    .drawing_words = model_zig.nodes_max * @typeInfo(model_zig.DrawingWords).array.len,
    .blocks = entities_max * 2,
    .primitives = model_zig.primitives_max,
    .hit_areas = model_zig.areas_max,
};

pub const FrameSystem = struct {
    pub const name = "frame";
    /// What a passing run proves. Each one has a fault in `tests/faults.zon` that breaks it, apart
    /// from the last one: there the allocator panics.
    pub const checks = [_][]const u8{
        "incremental_equals_rebuild",
        "input_meets_presented_frame",
        "nothing_dirty_draws_nothing",
        "refusal_changes_nothing",
        "refusal_waits_for_a_change",
        "reading_is_what_is_shown",
        "memory_of_each_view",
        "no_allocation",
        "styles",
    };
    pub const milestones = [_]simulation.Milestone{
        .{ .check = "ten_million_events", .events = 10_000_000 },
    };
    pub const Event = union(enum) {
        edit: Edit,
        /// Somebody says that a view changed and it did not, or it no longer exists.
        mark: struct { entity: u32, is_stale: bool },
        change_root: u32,
        resize: struct { width: u32, height: u32 },
        build,
        submit,
        /// The frame that many numbers behind the last one.
        present: u32,
        discard: u32,
        /// In quarters of a pixel.
        click: struct { x: u32, y: u32 },
        /// A screen reader asks what is in the window.
        read,
    };
    pub const Options = struct {
        limits: core.FrameLimits,
        seed: u32,
        /// Half of the seeds do without them: a grid hides what is rare in rows and columns.
        has_grids: bool = true,
        has_drawings: bool = false,
    };
    pub const Situation = enum {
        refused_descriptions,
        refused_text_size,
        refused_texts,
        refused_glyphs,
        refused_text_parts,
        refused_keys,
        refused_paints,
        refused_grids,
        refused_drawings,
        refused_drawing_words,
        refused_view_depth,
        refused_views,
        refused_nodes,
        refused_blocks,
        refused_primitives,
        refused_hit_areas,
        refused_wrong_number,
        refused_and_waited,
        refused_and_then_fitted,
        nothing_to_draw,
        marked_without_being_open,
        painted_alone,
        painted_everything,
        skipped_unseen_views,
        skipped_unseen_blocks,
        /// Painted everything, and some of it was taken from the frame before.
        took_views_as_they_were,
        /// And they start in another place of the list of shapes.
        took_views_that_moved,
        /// And in another place of the list of areas.
        took_views_whose_areas_moved,
        /// While something floated in both frames.
        took_views_beside_a_float,
        kept_views,
        forgot_kept_views,
        brought_views_back,
        /// And something inside had changed while nobody showed it.
        brought_changed_views_back,
        moved_a_whole_view,
        reordered,
        destroyed_views,
        adopted,
        hidden,
        shown,
        root_changed,
        window_without_size,
        frame_replaced,
        frame_never_shown,
        presented_late,
        discarded,
        offered_again,
        clicked_handler,
        clicked_nothing,
        /// The frame on screen and the last one built give different answers.
        clicked_with_another_answer_coming,
        /// Outside of every view that floats, which are told.
        pressed_outside_floats,
        image_seen,
        letters_of_several_styles,
        line_cut_short,
        read_everything,
        read_what_fits,
        read_nothing_until_drawn,
        read_a_thing_inside_a_button,
    };

    /// One prepared, two submitted and one presented, and as many that are gone.
    const shots_count = 8;

    /// What the model knows of a frame that may still be seen.
    const Shot = struct {
        number: u64 = 0,
        state: core.FrameState = .gone,
        areas: []model_zig.Area,
        area_count: u32 = 0,
        floats: [core.floats_max]model_zig.Picture.Float = undefined,
        float_count: u32 = 0,
    };

    phased: *stdx.PhasedAllocator,
    plain_text: *core.PlainText,
    frame: core.Frame,
    limits: core.FrameLimits,
    model: Model,
    pictures: [3]Picture,
    /// Which one the tree holds and which one the scene shows. They differ after a frame that fits
    /// in the tree and not in the scene. The other one is free to draw how the window should be.
    held: ?u32 = null,
    seen: ?u32 = null,
    scratch: []u8,
    /// Marked since the tree last took a description.
    dirty: [entities_max]bool = @splat(false),
    /// The views of the last description that the tree took.
    open: [entities_max]?stdx.Handle = @splat(null),
    asked: [entities_max]bool = @splat(false),
    root_open: ?stdx.Handle = null,
    window_open: ?layout.Size = null,
    is_refused: bool = false,
    has_changed: bool = true,
    is_owed: bool = false,
    /// What went wrong while the frame was asking for content.
    description: DescriptionError!void = {},
    description_overflowed: bool = false,
    is_reading: bool = false,
    newest: u64 = 0,
    /// In no order. A number that is not here belongs to a frame that is gone.
    shots: [shots_count]Shot,
    situations: *std.EnumArray(Situation, u64),

    const DescriptionError = error{
        DescribedDestroyedView,
        DescribedTwice,
        DescribedUnmarkedView,
    };

    pub fn random_options(prng: *stdx.Prng) Options {
        var limits = limits_ample;
        if (prng.chance(25)) limits.descriptions = prng.between(4, 40);
        if (prng.chance(25)) limits.text_size = prng.between(1, 100);
        if (prng.chance(25)) limits.texts = prng.between(1, 8);
        if (prng.chance(25)) limits.glyphs = 16 * prng.between(1, 8);
        if (prng.chance(25)) limits.text_parts = prng.between(1, 6);
        if (prng.chance(25)) limits.keys = prng.between(1, 8);
        if (prng.chance(25)) limits.view_depth = prng.between(1, 4);
        if (prng.chance(25)) limits.views = prng.between(1, 8);
        if (prng.chance(25)) limits.nodes = prng.between(4, 40);
        if (prng.chance(25)) limits.blocks = prng.between(1, 10);
        if (prng.chance(25)) limits.primitives = prng.between(1, 20);
        if (prng.chance(25)) limits.hit_areas = prng.between(1, 20);
        const seed: u32 = @truncate(prng.next());
        // Last, so that the ones of older seeds stay the same.
        if (prng.chance(25)) limits.paints = prng.between(1, 3);
        if (prng.chance(25)) limits.grids = prng.between(1, 3);
        const has_grids = prng.chance(50);
        const has_drawings = prng.chance(50);
        if (prng.chance(25)) limits.drawings = prng.between(1, 4);
        if (prng.chance(25)) limits.drawing_words = prng.between(1, 200);
        return .{
            .limits = limits,
            .seed = seed,
            .has_grids = has_grids,
            .has_drawings = has_drawings,
        };
    }

    pub fn init(
        arena: std.mem.Allocator,
        options: Options,
        situations: *std.EnumArray(Situation, u64),
    ) !FrameSystem {
        const phased = try arena.create(stdx.PhasedAllocator);
        phased.* = .{ .parent = arena };
        var model: Model = .init(.{ .width = 80, .height = 60 }, options.seed);
        model.has_grids = options.has_grids;
        model.has_drawings = options.has_drawings;
        var shots: [shots_count]Shot = undefined;
        for (&shots) |*shot| {
            shot.* = .{ .areas = try arena.alloc(model_zig.Area, model_zig.nodes_max) };
        }
        var system: FrameSystem = .{
            .phased = phased,
            .plain_text = try arena.create(core.PlainText),
            .frame = try .init(phased.allocator(), options.limits, model.window),
            .limits = options.limits,
            .model = model,
            .pictures = .{ try .init(arena), try .init(arena), try .init(arena) },
            .scratch = try arena.alloc(u8, 8 << 20),
            .shots = shots,
            .situations = situations,
        };
        system.plain_text.* = .{};
        system.frame.text_maker = system.plain_text.maker();
        // From here on, asking for memory ends the program.
        phased.start_running();
        system.frame.set_root(model.handle_of(model.root));
        return system;
    }

    pub fn random_event(_: *const FrameSystem, prng: *stdx.Prng) Event {
        return switch (prng.below(100)) {
            0...39 => .{ .edit = .{
                .entity = prng.below(entities_max),
                .operation = random_operation(prng),
                .at = prng.below(model_zig.elements_max),
                .value = @truncate(prng.next()),
            } },
            40...41 => .{ .mark = .{
                .entity = prng.below(entities_max),
                .is_stale = prng.chance(30),
            } },
            42 => .{ .change_root = @truncate(prng.next()) },
            43...45 => .{
                .resize = .{
                    .width = prng.below(160),
                    // Often without height: then most views are skipped, and some change like that.
                    .height = prng.below(160) -| 60,
                },
            },
            46...69 => .build,
            70...78 => .submit,
            79...87 => .{ .present = prng.below(4) },
            88...90 => .{ .discard = prng.below(3) },
            91...97 => .{ .click = .{ .x = prng.below(80 * 4), .y = prng.below(60 * 4) } },
            else => .read,
        };
    }

    /// Mostly small changes: after removing half of the window there is little left to get wrong.
    fn random_operation(prng: *stdx.Prng) model_zig.Operation {
        return switch (prng.below(100)) {
            0...10 => .insert,
            11...14 => .hide,
            15...18 => .show,
            19...21 => .adopt,
            22...33 => .nest,
            34...47 => .remove,
            48...55 => .swap,
            56...63 => .to_front,
            64...67 => .rekey,
            68...73 => .restyle,
            74...79 => .rewrite,
            80...82 => .rekeys,
            83...85 => .relook,
            86...88 => .clip,
            89...92 => .answer,
            93...94 => .replace,
            95...96 => .adopt,
            97 => .spoil,
            else => .heal,
        };
    }

    pub fn simpler(event: Event) ?Event {
        switch (event) {
            .edit => |edit| {
                var other = edit;
                if (edit.value > 0) other.value /= 2 else if (edit.at > 0) other.at /= 2 else {
                    if (edit.entity == 0) return null;
                    other.entity /= 2;
                }
                return .{ .edit = other };
            },
            .mark => |view| {
                if (view.entity == 0) return null;
                return .{ .mark = .{ .entity = view.entity / 2, .is_stale = view.is_stale } };
            },
            .change_root => |value| return if (value == 0) null else .{ .change_root = value / 2 },
            .resize => |size| {
                if (size.width == 0 and size.height == 0) return null;
                return .{ .resize = .{ .width = size.width / 2, .height = size.height / 2 } };
            },
            .present => |age| return if (age == 0) null else .{ .present = age - 1 },
            .discard => |age| return if (age == 0) null else .{ .discard = age - 1 },
            .click => |point| {
                if (point.x == 0 and point.y == 0) return null;
                return .{ .click = .{ .x = point.x / 2, .y = point.y / 2 } };
            },
            .build, .submit, .read => return null,
        }
    }

    fn note(system: *FrameSystem, situation: Situation) void {
        system.situations.getPtr(situation).* += 1;
    }

    pub fn apply(system: *FrameSystem, _: std.mem.Allocator, event: Event) !u64 {
        switch (event) {
            .edit => |edit| system.edit_view(edit),
            .mark => |view| system.mark_unchanged(view.entity, view.is_stale),
            .change_root => |value| system.change_root(value),
            .resize => |size| system.resize(.{
                .width = @floatFromInt(size.width),
                .height = @floatFromInt(size.height),
            }),
            .build => return system.build(),
            .read => return system.read(),
            .submit => return system.submit(),
            .present => |age| return system.present(age),
            .discard => |age| return system.discard(age),
            .click => |point| return system.click(
                @as(f32, @floatFromInt(point.x)) / 4,
                @as(f32, @floatFromInt(point.y)) / 4,
            ),
        }
        return 0;
    }

    // What the app does.

    fn edit_view(system: *FrameSystem, edit: Edit) void {
        const edited = system.model.apply(edit);
        for (edited.changed) |changed| {
            const entity = changed orelse continue;
            system.mark(system.model.handle_of(entity));
        }
        switch (edited.kind) {
            .nothing, .edited => {},
            .reordered => system.note(.reordered),
            .destroyed_views => system.note(.destroyed_views),
            .adopted => system.note(.adopted),
            .hidden => system.note(.hidden),
            .shown => system.note(.shown),
        }
    }

    fn mark_unchanged(system: *FrameSystem, entity: u32, is_stale: bool) void {
        var handle = system.model.handle_of(entity);
        if (is_stale) handle.generation -%= 2;
        system.mark(handle);
    }

    fn mark(system: *FrameSystem, handle: stdx.Handle) void {
        system.frame.mark(handle);
        if (system.is_open(handle)) {
            system.dirty[handle.index] = true;
            system.has_changed = true;
        } else {
            system.note(.marked_without_being_open);
            if (system.is_refused) system.has_changed = true;
        }
    }

    fn is_open(system: *const FrameSystem, handle: stdx.Handle) bool {
        return std.meta.eql(system.open[handle.index], handle);
    }

    fn change_root(system: *FrameSystem, value: u32) void {
        if (!system.model.change_root(value)) return;
        system.frame.set_root(system.model.handle_of(system.model.root));
        system.has_changed = true;
        system.note(.root_changed);
    }

    fn resize(system: *FrameSystem, window: layout.Size) void {
        if (std.meta.eql(window, system.model.window)) return;
        system.model.window = window;
        system.frame.resize(window);
        system.has_changed = true;
        if (window.width == 0 or window.height == 0) system.note(.window_without_size);
    }

    // Content, when the frame asks for it.

    fn source(system: *FrameSystem) core.Source {
        return .{ .context = system, .describe = describe };
    }

    fn describe(
        context: *anyopaque,
        view: stdx.Handle,
        builder: *core.Builder,
    ) error{DescriptionFull}!void {
        const system: *FrameSystem = @ptrCast(@alignCast(context));
        errdefer system.description_overflowed = true;
        system.check_question(view) catch |failure| {
            system.description = failure;
            return builder.leaf(.{});
        };
        system.asked[view.index] = true;
        try describe_parts(&system.model, system.model.entities[view.index].slice(), builder);
    }

    fn check_question(system: *const FrameSystem, view: stdx.Handle) DescriptionError!void {
        if (!system.model.is_current(view)) return error.DescribedDestroyedView;
        if (system.asked[view.index]) return error.DescribedTwice;
        if (system.is_reading) {
            return if (system.is_open(view)) {} else error.DescribedUnmarkedView;
        }
        if (system.dirty[view.index] or !system.is_open(view)) return;
        // It may have moved inside another element, and then who shows it has been asked too.
        const is_root = view.index == system.model.root;
        if (is_root and !std.meta.eql(system.root_open, view)) return;
        const parent = system.model.parent_of(view.index) orelse return error.DescribedUnmarkedView;
        if (!system.asked[parent]) return error.DescribedUnmarkedView;
    }

    fn describe_parts(
        model: *const Model,
        parts: []const model_zig.Part,
        builder: *core.Builder,
    ) error{DescriptionFull}!void {
        var depth: u32 = 0;
        for (parts) |part| {
            while (depth > part.depth) : (depth -= 1) builder.close();
            var element = part.element;
            const keys = part.keys_said();
            if (keys) |*said| element.keys = said;
            if (model.template_of(&element)) |template| {
                try builder.open_grid(element, template);
            } else if (model.drawing_of(&element) != model_zig.none) {
                const seed = model.drawing_of(&element);
                var pen = try builder.open_drawing(element, .{ .space = model_zig.space_of(seed) });
                try model_zig.draw_with(&pen, seed);
            } else try builder.open(element);
            if (model_zig.said_of(&element)) |access| try builder.say(access);
            depth += 1;
        }
        while (depth > 0) : (depth -= 1) builder.close();
    }

    // Building.

    /// Whether what the scene shows is not what the app holds.
    fn is_behind(system: *const FrameSystem) bool {
        if (system.held == null or system.held != system.seen) return true;
        for (system.dirty) |is_dirty| if (is_dirty) return true;
        if (!std.meta.eql(system.window_open, system.model.window)) return true;
        const root = system.model.handle_of(system.model.root);
        return !std.meta.eql(system.root_open, root);
    }

    fn build(system: *FrameSystem) !u64 {
        const is_tried = system.has_changed and system.is_behind();
        system.asked = @splat(false);
        system.description = {};
        system.description_overflowed = false;
        const result = system.frame.build(system.source());
        try system.description;
        // Or the window would draw for ever. One that was refused is seen in the next build.
        const wants_more = result != .refused and system.frame.has_changed;
        if (wants_more) return error.WantsMoreWithoutChange;
        if (!is_tried) return system.check_untried(result);

        system.has_changed = false;
        const now = for ([_]u32{ 0, 1, 2 }) |index| {
            if (system.held != index and system.seen != index) break index;
        } else unreachable;
        system.pictures[now].draw(&system.model);
        switch (result) {
            .nothing => return error.ChangeNotDrawn,
            .refused => |refusal| try system.check_refusal(refusal, now),
            .prepared => |number| {
                try system.check_prepared(now);
                try system.start_shot(number);
            },
        }
        const primitives = std.mem.sliceAsBytes(system.frame.scene.items());
        return std.hash.Wyhash.hash(@backingInt(result), primitives);
    }

    /// Nothing changed, or nothing since it did not fit.
    fn check_untried(system: *FrameSystem, result: core.FrameResult) !u64 {
        if (result == .refused) return error.RefusedAgainWithoutChange;
        for (system.asked) |was_asked| if (was_asked) return error.DescribedWithoutNeed;
        if (system.is_owed) {
            if (result != .prepared) return error.ForgotDiscardedFrame;
            system.note(.offered_again);
            try checks_zig.check_seen(&system.frame, &system.pictures[system.seen.?]);
            try system.start_shot(result.prepared);
            return 1;
        }
        if (result != .nothing) return error.DrewWithoutChange;
        system.note(if (system.is_refused) .refused_and_waited else .nothing_to_draw);
        return 0;
    }

    fn check_prepared(system: *FrameSystem, now: u32) !void {
        if (system.description_overflowed) return error.AcceptedWhenFull;
        const picture = &system.pictures[now];
        if (picture.is_wrong) return error.AcceptedWrongNumber;
        try checks_zig.check_fits(picture.needs, system.limits);
        // First the promise of P6, so that its failures have their own name.
        try system.check_rebuild();
        try checks_zig.check_seen(&system.frame, picture);
        try checks_zig.check_tree(&system.frame, picture);
        for (system.frame.scene.items()) |primitive| {
            if (primitive.kind == .named_image) break system.note(.image_seen);
        }
        if (picture.needs.text_parts > 0) system.note(.letters_of_several_styles);
        for (system.frame.scene.items()) |primitive| {
            // What `PlainText` writes for a "…".
            const is_letter = primitive.kind == .named_glyph;
            if (is_letter and primitive.name & 0xff == '~') break system.note(.line_cut_short);
        }
        if (system.is_refused) system.note(.refused_and_then_fitted);
        system.note(switch (system.frame.painted) {
            .some_views => .painted_alone,
            .everything => .painted_everything,
            .nothing => return error.PaintedNothing,
        });
        if (system.frame.unseen_count > 0) system.note(.skipped_unseen_views);
        if (system.frame.unseen_blocks_count > 0) system.note(.skipped_unseen_blocks);
        if (system.frame.painted == .everything and system.frame.taken_count > 0) {
            system.note(.took_views_as_they_were);
            const before = &system.pictures[system.seen.?];
            const has_floats = before.float_count > 0 and picture.float_count > 0;
            if (has_floats) system.note(.took_views_beside_a_float);
            for (system.frame.tree.views) |*view| {
                if (view.place.shift.shapes != 0) system.note(.took_views_that_moved);
                if (view.place.shift.areas != 0) system.note(.took_views_whose_areas_moved);
            }
        }
        system.note_kept();
        system.hold(now);
        system.seen = now;
        system.is_refused = false;
    }

    fn note_kept(system: *FrameSystem) void {
        const tree = &system.frame.tree;
        const update = &system.frame.update;
        if (tree.kept_oldest != layout.none) system.note(.kept_views);
        if (update.forgotten_count > 0) system.note(.forgot_kept_views);
        for (update.returning[0..update.returning_count]) |back| {
            system.note(.brought_views_back);
            if (tree.views[back.slot].leaving == update.epoch) system.note(.moved_a_whole_view);
            var inside = tree.views_inside(back.slot);
            while (inside.next()) |slot| for (update.described()) |view| {
                if (view.slot == slot) system.note(.brought_changed_views_back);
            };
        }
    }

    /// The tree has taken everything that was described.
    fn hold(system: *FrameSystem, now: u32) void {
        const picture = &system.pictures[now];
        system.dirty = @splat(false);
        system.open = @splat(null);
        for (picture.owner[0..picture.needs.nodes]) |entity| {
            system.open[entity] = picture.handles[entity];
        }
        system.root_open = system.model.handle_of(system.model.root);
        system.window_open = system.model.window;
        system.held = now;
    }

    fn check_rebuild(system: *FrameSystem) !void {
        var memory: std.heap.FixedBufferAllocator = .init(system.scratch);
        var other: core.Frame = try .init(memory.allocator(), limits_ample, system.model.window);
        other.text_maker = system.plain_text.maker();
        other.set_root(system.model.handle_of(system.model.root));
        system.asked = @splat(false);
        // To this one every view is new.
        const open = system.open;
        system.open = @splat(null);
        defer system.open = open;
        if (other.build(system.source()) != .prepared) return error.RebuildRefused;
        try system.description;
        try checks_zig.check_same(&system.frame, &other);
    }

    fn check_refusal(system: *FrameSystem, refusal: core.FrameRefusal, now: u32) !void {
        const picture = &system.pictures[now];
        if (!system.model.is_current(refusal.view)) return error.RefusalWithWrongView;
        system.is_refused = true;
        switch (refusal.cause) {
            .full => |full| {
                const needed = try checks_zig.check_full(full, picture.needs, system.limits);
                if (!needed and !system.description_overflowed) return error.RefusedWithRoom;
                if (system.note_refusal(full.pool)) {
                    if (picture.is_wrong) return error.AcceptedWrongNumber;
                    system.hold(now);
                }
            },
            .wrong_number => {
                if (!picture.is_wrong) return error.RefusedRightNumbers;
                system.note(.refused_wrong_number);
            },
        }

        // What is seen stays, whatever the tree holds.
        if (system.seen) |seen| {
            try checks_zig.check_seen(&system.frame, &system.pictures[seen]);
        } else if (system.frame.scene.items().len > 0) return error.SceneChanged;
        if (system.held) |held| {
            try checks_zig.check_tree(&system.frame, &system.pictures[held]);
        } else {
            const kept = try checks_zig.count_kept(&system.frame);
            const used = system.frame.tree.node_slots.used();
            if (used != kept.nodes) return error.NodesForgotten;
        }
    }

    /// True when only the painting did not fit. That is known after the layout, so the tree already
    /// has the change.
    fn note_refusal(system: *FrameSystem, pool: core.FramePool) bool {
        const situation: Situation, const is_held = switch (pool) {
            // Too deep to be reached at random. src/core/frame_test.zig goes there on purpose.
            .clips => return true,
            .descriptions => .{ .refused_descriptions, false },
            .text_size => .{ .refused_text_size, false },
            .texts => .{ .refused_texts, false },
            .glyphs => .{ .refused_glyphs, false },
            .text_parts => .{ .refused_text_parts, false },
            .keys => .{ .refused_keys, false },
            .paints => .{ .refused_paints, false },
            .grids => .{ .refused_grids, false },
            .drawings => .{ .refused_drawings, false },
            .drawing_words => .{ .refused_drawing_words, false },
            // `check_full` refused it already.
            .scrolls, .drawing_sheet => unreachable,
            .view_depth => .{ .refused_view_depth, false },
            .views => .{ .refused_views, false },
            .nodes => .{ .refused_nodes, false },
            .blocks => .{ .refused_blocks, false },
            .primitives => .{ .refused_primitives, true },
            .hit_areas => .{ .refused_hit_areas, true },
        };
        system.note(situation);
        return is_held;
    }

    // What somebody hears who does not see it.

    fn read(system: *FrameSystem) !u64 {
        const can_read = !system.is_behind();
        system.asked = @splat(false);
        system.description = {};
        system.description_overflowed = false;
        system.is_reading = true;
        defer system.is_reading = false;
        const result = system.frame.read(system.source());
        try system.description;
        const reading = result orelse {
            if (can_read) return error.ReadNothing;
            system.note(.read_nothing_until_drawn);
            return 0;
        };
        if (!can_read) return error.ReadWhatIsNotShown;
        if (reading.is_whole == system.description_overflowed) return error.ReadInPart;
        if (!reading.is_whole) {
            system.note(.read_what_fits);
            return 1;
        }
        const picture = &system.pictures[system.held.?];
        const heard = try checks_zig.check_reading(&reading, picture);
        system.note(.read_everything);
        if (heard.has_thing_inside) system.note(.read_a_thing_inside_a_button);
        return heard.hash;
    }

    // What becomes of a frame.

    fn start_shot(system: *FrameSystem, number: u64) !void {
        if (number != system.newest + 1) return error.NumberNotNext;
        for (&system.shots) |*shot| {
            if (shot.state != .prepared) continue;
            shot.state = .gone;
            system.note(.frame_replaced);
        }
        system.newest = number;
        system.is_owed = false;
        var oldest: ?*Shot = null;
        for (&system.shots) |*shot| {
            if (shot.state != .gone) continue;
            if (oldest == null or shot.number < oldest.?.number) oldest = shot;
        }
        const shot = oldest orelse return error.TooManyFramesAlive;
        const picture = &system.pictures[system.seen.?];
        shot.number = number;
        shot.state = .prepared;
        shot.float_count = picture.float_count;
        @memcpy(shot.floats[0..shot.float_count], picture.floats[0..picture.float_count]);
        shot.area_count = picture.needs.hit_areas;
        @memcpy(shot.areas[0..shot.area_count], picture.areas[0..shot.area_count]);
        try system.check_states();
    }

    fn find_shot(system: *FrameSystem, number: u64) ?*Shot {
        for (&system.shots) |*shot| if (shot.number == number) return shot;
        return null;
    }

    fn submit(system: *FrameSystem) !u64 {
        if (system.newest == 0) return 0;
        const shot = system.find_shot(system.newest).?;
        if (shot.state != .prepared) return 0;
        var submitted: u32 = 0;
        for (system.shots) |other| submitted += @intFromBool(other.state == .submitted);
        if (system.frame.can_submit() != (submitted < 2)) return error.WrongRoomToSubmit;
        if (submitted == 2) return 0;
        system.frame.submit(shot.number);
        shot.state = .submitted;
        try system.check_states();
        return 1;
    }

    fn present(system: *FrameSystem, age: u32) !u64 {
        if (age >= system.newest) return 0;
        const number = system.newest - age;
        const found = system.find_shot(number);
        const state = if (found) |shot| shot.state else .gone;
        // Nobody can show what was not given to the compositor.
        if (state == .prepared) return 0;
        const is_news = state == .submitted;
        if (system.frame.present(number) != is_news) return error.PresentAnsweredWrong;
        if (!is_news) {
            system.note(.presented_late);
            return 0;
        }
        for (&system.shots) |*other| {
            if (other.number >= number or other.state == .gone) continue;
            if (other.state == .submitted) system.note(.frame_never_shown);
            other.state = .gone;
        }
        found.?.state = .presented;
        try system.check_states();
        return 1;
    }

    fn discard(system: *FrameSystem, age: u32) !u64 {
        if (age >= system.newest) return 0;
        const number = system.newest - age;
        const found = system.find_shot(number);
        const state = if (found) |shot| shot.state else .gone;
        const is_alive = state == .prepared or state == .submitted;
        if (system.frame.discard(number) != is_alive) return error.DiscardAnsweredWrong;
        if (!is_alive) return 0;
        found.?.state = .gone;
        if (age == 0) system.is_owed = true;
        system.note(.discarded);
        try system.check_states();
        return 1;
    }

    fn check_states(system: *FrameSystem) !void {
        for (system.shots) |shot| {
            if (shot.number == 0) continue;
            if (system.frame.state_of(shot.number) != shot.state) return error.WrongFrameState;
        }
    }

    fn click(system: *FrameSystem, x: f32, y: f32) !u64 {
        var expected: ?core.Handler = null;
        var coming: ?core.Handler = null;
        var outside: core.Outside = .{};
        for (system.shots) |shot| {
            const answer = model_zig.resolve(shot.areas[0..shot.area_count], x, y);
            if (shot.state == .presented) {
                expected = answer;
                outside = model_zig.outside_floats(shot.floats[0..shot.float_count], x, y);
            }
            if (shot.number == system.newest) coming = answer;
        }
        const found = system.frame.resolve(x, y);
        if (!std.meta.eql(found, expected)) return error.ClickWentElsewhere;
        const told = system.frame.outside_floats(x, y);
        if (told.count != outside.count) return error.OutsideToldWrong;
        for (told.handlers[0..told.count], outside.handlers[0..outside.count]) |one, other| {
            if (!std.meta.eql(one, other)) return error.OutsideToldWrong;
        }
        if (outside.count > 0) system.note(.pressed_outside_floats);
        system.note(if (found == null) .clicked_nothing else .clicked_handler);
        const differs = !std.meta.eql(expected, coming);
        if (differs) system.note(.clicked_with_another_answer_coming);
        return if (found) |handler| handler.argument + 1 else 0;
    }
};
