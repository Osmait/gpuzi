//! What guards the code: every check that `zig build ci` runs.
//!
//! Each check leaves a ledger: a file with the names of what ran and passed.

const std = @import("std");
const manifest = @import("../build.zig.zon");
const registry = @import("../tools/registry.zig");
const examples = @import("examples.zig");
const modules = @import("library.zig");

const LazyPath = std.Build.LazyPath;
const Module = std.Build.Module;
const Optimize = std.builtin.Optimize;
const Step = std.Build.Step;

const layers: []const registry.Layer = @import("../plan/layers.zon");
const faults: []const registry.Fault = @import("../tests/faults.zon");

/// The system of a fault that a whole app has to notice starts so, and ends with its name.
const whole_app = "whole_app.";
const tight = "tight.";
const controls = "controls.";

const Panic = struct { name: []const u8, message: []const u8 };
const no_window = "window 1 is not there: `Ui.Options.windows` is 1, and it takes from " ++
    "1 to 16";
/// One for each case of `tests/panics.zig`, with what it has to say.
const panics = [_]Panic{
    .{ .name = "assert", .message = "assertion failed" },
    .{ .name = "allocation_after_init", .message = "allocation after init" },
    .{ .name = "double_lease", .message = "panics.Counter 0 is already leased" },
    .{ .name = "double_release", .message = "panics.Counter 0 was released twice" },
    .{ .name = "repeated_kind", .message = "panics.Counter is twice in the list" },
    .{ .name = "unlisted_kind", .message = "panics.Unfinished is not in the list" },
    .{ .name = "unfinished_view", .message = "panics.Unfinished did not close" },
    .{ .name = "drag_without_key", .message = "what hears something has no key" },
    .{ .name = "reversed_list", .message = "`.stays = .at_its_end` is for a chat" },
    .{
        .name = "change_while_describing",
        .message = "nothing can change while a view describes itself",
    },
    .{ .name = "endless_telling", .message = "handlers tell each other without end" },
    .{ .name = "telling_from_outside", .message = "was told to panics.Echo while" },
    .{ .name = "window_without_size", .message = "a window cannot open as 0 by 32" },
    .{
        .name = "wrong_limit",
        .message = "`Ui.Options.limits.glyphs` cannot be 1000: it takes 16 or more, " ++
            "in multiples of 16",
    },
    .{
        .name = "wrong_atlas",
        .message = "`HeadlessApp.Options.glyphs.pictures_side` cannot be 8192: it takes " ++
            "from 8 to 4096, in multiples of 8",
    },
    .{
        .name = "too_many_channels",
        .message = "`Ui.Options.sources.channels` cannot be 5: it takes from 0 to 4",
    },
    .{
        .name = "short_channel",
        .message = "a channel of `Ui.Options.sources.channels` cannot have 15 bytes: it " ++
            "takes 16 or more",
    },
    .{
        .name = "too_many_global_shortcuts",
        .message = "`Ui.Options.sources.desktop.global_shortcuts` cannot be 65: it " ++
            "takes from 0 to 64",
    },
    .{
        .name = "wrong_tray",
        .message = "`Ui.Options.sources.desktop.tray.side_max` cannot be 1024: it " ++
            "takes from 1 to 512",
    },
    .{ .name = "window_opened", .message = no_window },
    .{ .name = "window_closed", .message = no_window },
    .{ .name = "window_hidden", .message = no_window },
    .{ .name = "window_raised", .message = no_window },
    .{ .name = "window_asked", .message = no_window },
    .{
        .name = "too_many_buttons",
        .message = "`Notice.buttons` cannot be 9: it takes from 0 to 8",
    },
    .{ .name = "too_deep", .message = "a view has more than 64 elements inside" },
    .{ .name = "too_many_columns", .message = "a grid takes no more than 16 columns" },
};

const Mistake = struct { name: []const u8, message: ?[]const u8 };
/// Programs that must not compile, and what the compiler has to say.
const mistakes = [_]Mistake{
    // Proves that the others fail because of their mistake.
    .{ .name = "none", .message = null },
    .{
        .name = "state_pointer",
        .message = "compile_errors.Form.state.texts[].?.bytes is a pointer, " ++
            "and the state of an entity cannot have any: it is copied, saved and " ++
            "restored. Keep an Entity, or move the field to `data`",
    },
    .{
        .name = "outside_state",
        .message = "compile_errors.Loose.count is outside `state` and `data`. " ++
            "What is saved and restored goes in `state`, and what has its own memory " ++
            "goes in `data`",
    },
    .{
        .name = "data_without_deinit",
        .message = "compile_errors.Leak has data and no public `deinit` that frees it",
    },
    .{
        .name = "unknown_handler",
        .message = "compile_errors.Counter.incremet is not a public function",
    },
    .{
        .name = "handler_shape",
        .message = "compile_errors.Counter.reset cannot be a handler. It has to be " ++
            "`fn (*compile_errors.Counter, *Context(compile_errors.Counter)) void`, " ++
            "or have one argument more",
    },
    .{
        .name = "handler_argument",
        .message = "compile_errors.Counter.rename takes a []const u8. The argument of " ++
            "a handler is an integer of up to 64 bits, a float, a packed struct, a bool, an " ++
            "enum or an Entity",
    },
    .{
        .name = "handler_in_another_field",
        .message = "error: expected type '?handler.HandlerOf(keys.Typed)', " ++
            "found 'handler.HandlerOf(void)'",
    },
    .{
        .name = "handler_not_given",
        .message = "error: expected type '?handler.HandlerOf(void)', " ++
            "found 'handler.HandlerOf(u32)'",
    },
    .{
        .name = "not_a_view",
        .message = "compile_errors.Counter is not a view: it has no public `describe`",
    },
    .{
        .name = "change_while_describing",
        .message = "error: expected type '*T', found '*const T'",
    },
    .{
        .name = "unknown_action",
        .message = "the shortcut \"ctrl+q\" is for compile_errors.Action.quitt, " ++
            "which does not exist",
    },
    .{
        .name = "unknown_key",
        .message = "\"ctrl+entr\" is not a shortcut: there is no key called " ++
            "\"entr\"",
    },
    .{
        .name = "repeated_shortcut",
        .message = "the shortcut \"shift+ctrl+Q\" is there twice",
    },
    .{
        .name = "channel_for_window",
        .message = "error: expected type 'window.WindowIndex', found 'message.ChannelIndex'",
    },
};

/// `2/6` is the second of six parts. `none` leaves them all to other computers.
pub const Shard = struct {
    index: Part,
    count: Part,

    const Part = u16;

    pub const whole: Shard = .{ .index = 1, .count = 1 };
    pub const none: Shard = .{ .index = 0, .count = 1 };

    pub fn parse(text: []const u8) ?Shard {
        if (std.mem.eql(u8, text, "none")) return none;
        const slash = std.mem.indexOfScalar(u8, text, '/') orelse return null;
        const index = std.fmt.parseInt(Part, text[0..slash], 10) catch return null;
        const count = std.fmt.parseInt(Part, text[slash + 1 ..], 10) catch return null;
        if (index == 0 or index > count) return null;
        return .{ .index = index, .count = count };
    }

    pub fn from_options(b: *std.Build) Shard {
        const help = "The part of the faults that this computer tries, such as 2/6, or none";
        const text = b.option([]const u8, "shard", help) orelse return whole;
        return parse(text) orelse std.debug.panic("-Dshard={s} is not like 2/6, nor none", .{text});
    }

    /// Whether this part has the fault at `position` of the list. Each one is in a single part.
    fn has(shard: Shard, position: usize) bool {
        return shard.index > 0 and position % shard.count == shard.index - 1;
    }
};

pub const Harness = struct {
    b: *std.Build,
    target: std.Build.ResolvedTarget,
    /// The ledgers of every check.
    checks: std.ArrayList(LazyPath),
    /// To finish sooner while working. The plan then misses the other ones, and says so.
    module: ?[]const u8,
    only: ?[]const u8,
    fault: ?[]const u8,
    /// The part of the faults that this computer tries, when several share them.
    shard: Shard,
    /// The names of the ones that it leaves to the others. The verifier says how many they are.
    elsewhere: std.ArrayList(u8) = .empty,
    /// Every example, compiled, and every tool to measure. ci depends on it.
    examples: *std.Build.Step,
    /// The tests of a Mac also run with what an app takes to other ones.
    has_own_text: bool,
    /// `zig build check`: what says the most in about a minute.
    short: *Step,
    /// The steps that `-Dmodule` chooses from, with how many tests it left in each one.
    tested: std.AutoArrayHashMapUnmanaged(*Step, u32) = .empty,

    fn record(harness: *Harness, ledger: LazyPath) void {
        harness.checks.append(harness.b.graph.arena, ledger) catch @panic("OOM");
    }

    /// For checks that the build itself performs: the ledger exists only if `step` succeeded.
    fn record_step(harness: *Harness, step: *Step, name: []const u8) void {
        const files = harness.b.addWriteFiles();
        files.step.dependOn(step);
        harness.record(files.add("ledger", harness.b.fmt("{s}\n", .{name})));
    }

    fn create_module(
        harness: *Harness,
        root: LazyPath,
        optimize: Optimize,
        imports: []const Module.Import,
    ) *Module {
        return harness.b.createModule(.{
            .root_source_file = root,
            .target = harness.target,
            .optimize = optimize,
            .imports = imports,
        });
    }

    fn create_tool(harness: *Harness, comptime name: []const u8) *Step.Compile {
        return harness.b.addExecutable(.{
            .name = name,
            .root_module = harness.create_module(
                harness.b.path("tools/" ++ name ++ ".zig"),
                .safe,
                &.{},
            ),
        });
    }

    fn create_layers(
        harness: *Harness,
        optimize: Optimize,
        replacement: ?modules.Replacement,
    ) []const Module.Import {
        return modules.create_all_layers(harness.b, .{
            .target = harness.target,
            .optimize = optimize,
            .replacement = replacement,
            .with_tests = true,
            .has_own_text = harness.has_own_text,
        });
    }

    fn create_simulator(
        harness: *Harness,
        optimize: Optimize,
        replacement: ?modules.Replacement,
        /// Only this one, or all of them when it is empty.
        system: []const u8,
    ) *Module {
        const b = harness.b;
        const imports = harness.create_layers(optimize, replacement);
        const module = harness.create_module(
            b.path("src/simulator/simulator.zig"),
            optimize,
            imports,
        );
        const ledger = harness.create_module(b.path("tools/ledger.zig"), optimize, &.{});
        module.addImport("ledger", ledger);
        modules.share_test_fonts(module, imports);
        const options = b.addOptions();
        options.addOption([]const u8, "system", system);
        module.addImport("options", options.createModule());
        return module;
    }

    pub fn add_format(harness: *Harness) void {
        const b = harness.b;
        const files = [_][]const u8{ "build.zig", "build.zig.zon" };
        const folders = [_][]const u8{
            "bench", "build", "examples", "plan", "src", "tests", "tools",
        };
        const paths = files ++ folders;
        var list: [paths.len]LazyPath = undefined;
        for (&list, paths) |*item, path| item.* = b.path(path);
        const format = b.addFmt(.{ .paths = &list, .check = true });
        harness.record_step(&format.step, "fmt");
        harness.record_step(&format.step, "zig_version");
        harness.short.dependOn(&format.step);
    }

    pub fn add_tidy(harness: *Harness) void {
        const b = harness.b;
        const run = modules.run_here(b, harness.create_tool("tidy"));
        // It reads the whole repository, which the build cannot see.
        run.has_side_effects = true;
        run.addArg("--layers");
        run.addFileArg(b.path("plan/layers.zon"));
        run.addArg("--ledger");
        harness.record(run.addOutputFileArg("tidy"));
        const step = b.step("tidy", "Check the style rules");
        step.dependOn(&run.step);
        const mutants = modules.run_here(b, harness.create_tool("mutants"));
        mutants.has_side_effects = true;
        mutants.addPassthruArgs();
        b.step("mutants", "Look for mistakes that no test notices: -- MODULE --since REF")
            .dependOn(&mutants.step);
        const comments = harness.create_tool("comments");
        for ([_][]const u8{ "tidy", "comments" }) |name| {
            const compare = modules.run_here(b, comments);
            compare.has_side_effects = true;
            if (std.mem.eql(u8, name, "tidy")) {
                step.dependOn(&compare.step);
                harness.short.dependOn(step);
            } else {
                compare.addPassthruArgs();
                b.step(name, "Look for comments that lost their place since a commit")
                    .dependOn(&compare.step);
            }
        }
    }

    pub fn add_tests(harness: *Harness) void {
        const b = harness.b;
        const step = b.step("test", "Run the unit tests in debug and safe modes");
        for ([_]Optimize{ .debug, .safe }) |optimize| {
            for (harness.create_layers(optimize, null)) |layer| {
                harness.add_test(step, layer.name, layer.module);
            }
            harness.add_test(step, "simulator", harness.create_simulator(optimize, null, ""));
            for ([_][]const u8{
                "tidy",        "comments", "plan",    "mutate",            "guide",
                "taffy_cases", "bundle",   "allowed", "counted_allocator", "instructions",
                "mutants",     "ledger",
            }) |name| {
                const root = b.path(b.fmt("tools/{s}.zig", .{name}));
                harness.add_test(step, name, harness.create_module(root, optimize, &.{}));
            }
            if (modules.is_macos(harness.target)) {
                const tool = examples.create_mac_app_tool(b, harness.target, optimize);
                harness.add_test(step, "mac_app", tool);
            }
            harness.add_test(step, "golden", harness.create_golden(optimize));
            harness.add_test(step, "taffy", harness.create_taffy(optimize));
            const layer_modules = harness.create_layers(optimize, null);
            const faults_root = b.path("tests/faults/faults.zig");
            const faults_module = harness.create_module(faults_root, optimize, layer_modules);
            faults_module.addImport("vulkan", modules.vulkan_bindings(b));
            const public = harness.create_public(optimize, layer_modules);
            faults_module.addImport("gpuzi", public);
            // They take the place of the libraries of Linux, which a Mac does not have.
            if (!modules.is_macos(harness.target)) harness.add_test(step, "faults", faults_module);
            harness.add_test(step, "gpuzi", public);
        }
        harness.add_published_tests();
    }

    /// The same tests of the layers as apps are given to people: without the checks of Zig, and
    /// with what the compiler only does then. A mistake of it, or a value that nobody wrote, is
    /// silent.
    fn add_published_tests(harness: *Harness) void {
        const b = harness.b;
        const step = b.step("test-published", "Run the unit tests in fast and small modes");
        // In small mode, this Zig writes over a register that is still needed on ARM, where LLVM
        // makes one function of pieces of code that repeat. Nothing here can turn that off, and
        // which of our functions it breaks changes with each change of the program.
        const is_small_right = !harness.target.result.cpu.arch.isAARCH64();
        const modes: []const Optimize = if (is_small_right) &.{ .fast, .small } else &.{.fast};
        for (modes) |optimize| {
            const imports = harness.create_layers(optimize, null);
            for (imports) |layer| harness.add_published_test(step, layer.name, layer.module);
            const simulator = harness.create_simulator(optimize, null, "");
            harness.add_published_test(step, "simulator", simulator);
            harness.add_published_test(step, "golden", harness.create_golden(optimize));
            const others = harness.create_layers(optimize, null);
            const public = harness.create_public(optimize, others);
            harness.add_published_test(step, "gpuzi", public);
        }
    }

    fn add_published_test(
        harness: *Harness,
        step: *Step,
        name: []const u8,
        module: *Module,
    ) void {
        if (!harness.has_test(step, name)) return;
        const b = harness.b;
        const tests = b.addTest(.{
            .name = name,
            .root_module = module,
            .test_runner = .{ .path = b.path("tools/test_runner.zig"), .mode = .simple },
        });
        const run = modules.run_here(b, tests);
        run.addArgs(&.{ "--module", name, "--ledger" });
        // Each test is already in the one of the other modes.
        _ = run.addOutputFileArg("tests");
        if (harness.only) |text| run.addArgs(&.{ "--only", text });
        const said = b.fmt("published.{s}@{t}", .{ name, module.optimize.? });
        harness.record_step(&run.step, said);
        step.dependOn(&run.step);
    }

    /// Whether `-Dmodule` leaves this one in, for a step that is made of the tests of modules.
    fn has_test(harness: *Harness, step: *Step, name: []const u8) bool {
        const is_wanted = if (harness.module) |only| std.mem.eql(u8, only, name) else true;
        const entry = harness.tested.getOrPutValue(harness.b.graph.arena, step, 0) catch
            @panic("OOM");
        entry.value_ptr.* += @intFromBool(is_wanted);
        return is_wanted;
    }

    /// Once all of the tests are there. A name of a module with a mistake would run nothing, and
    /// end well.
    pub fn check_module(harness: *Harness) void {
        const wanted = harness.module orelse return;
        const b = harness.b;
        for (harness.tested.keys(), harness.tested.values()) |step, count| {
            if (count > 0) continue;
            const words = b.fmt("{s} has no module called {s}", .{ step.name, wanted });
            step.dependOn(&b.addFail(words).step);
        }
    }

    /// The code of a Mac, its tests and the programs that use its windows, compiled for a Mac on
    /// any computer. Nobody asks for the programs, so nothing is linked and nothing of Apple is
    /// needed. A wrong selector, or a wrong type in `send`, is only found on a Mac.
    pub fn add_mac_code(harness: *Harness) void {
        const b = harness.b;
        const step = b.step("mac-code", "Compile the code of the Mac and its tests, anywhere");
        const target = b.resolveTargetQuery(.{ .cpu_arch = .aarch64, .os_tag = .macos });
        const imports = modules.create_all_layers(b, .{
            .target = target,
            .optimize = .debug,
            .with_tests = true,
            .is_linked = false,
        });
        for (imports) |layer| {
            const tests = b.addTest(.{
                .name = b.fmt("mac-{s}", .{layer.name}),
                .root_module = layer.module,
                .test_runner = .{ .path = b.path("tools/test_runner.zig"), .mode = .simple },
            });
            step.dependOn(&tests.step);
        }
        const version = b.addOptions();
        version.addOption([]const u8, "version", manifest.version);
        const gpuzi = b.createModule(.{
            .root_source_file = b.path("src/gpuzi.zig"),
            .target = target,
            .optimize = .debug,
            .imports = imports,
        });
        gpuzi.addImport("options", version.createModule());
        const basket = b.createModule(.{
            .root_source_file = b.path("examples/basket_view.zig"),
            .target = target,
            .optimize = .debug,
            .imports = &.{.{ .name = "gpuzi", .module = gpuzi }},
        });
        for ([_][]const u8{ "dialog", "popup", "text", "title_bar", "tray", "window" }) |name| {
            const program = b.addExecutable(.{
                .name = b.fmt("mac-{s}-check", .{name}),
                .root_module = b.createModule(.{
                    .root_source_file = b.path(b.fmt("tests/macos/{s}_check.zig", .{name})),
                    .target = target,
                    .optimize = .debug,
                    .imports = imports,
                }),
            });
            program.root_module.addImport("gpuzi", gpuzi);
            program.root_module.addImport("basket_view", basket);
            step.dependOn(&program.step);
        }
        harness.record_step(step, "mac_code");
    }

    /// The ones that open windows, so they need a Mac with somebody in it.
    pub fn add_mac_checks(harness: *Harness) void {
        const b = harness.b;
        harness.add_window_check();
        harness.add_text_check();
        const popup = b.path("tests/macos/popup_check.zig");
        harness.add_mac_check("popup", popup, "a menu that leaves its window");
        const dialog = b.path("tests/macos/dialog_check.zig");
        harness.add_mac_check("dialog", dialog, "two dialogs that close by themselves");
        const title_bar = b.path("tests/macos/title_bar_check.zig");
        harness.add_mac_check("title-bar", title_bar, "a title bar of the app");
        const tray = b.path("tests/macos/tray_check.zig");
        harness.add_mac_check("tray", tray, "an icon in the bar and a shortcut of any app");
    }

    /// The tests of the layers for Windows. With `-fwine` they run on Linux too. Some open a
    /// window, and Wine needs a screen for it, or its driver `null` in
    /// `HKCU\Software\Wine\Drivers`.
    pub fn add_windows_code(harness: *Harness) void {
        const b = harness.b;
        const help = "Add windows-code and windows-test, which download FreeType and HarfBuzz";
        if (!(b.option(bool, "windows", help) orelse false)) return;
        const step = b.step("windows-code", "Compile the code of Windows and its tests, anywhere");
        const run_step = b.step("windows-test", "Run the tests of Windows, there or with -fwine");
        const target = b.resolveTargetQuery(.{
            .cpu_arch = .x86_64,
            .os_tag = .windows,
            .abi = .gnu,
        });
        const imports = modules.create_all_layers(b, .{
            .target = target,
            .optimize = .debug,
            .with_tests = true,
        });
        for (imports) |layer| {
            const is_wanted = harness.has_test(step, layer.name);
            if (!harness.has_test(run_step, layer.name) or !is_wanted) continue;
            const tests = b.addTest(.{
                .name = b.fmt("windows-{s}", .{layer.name}),
                .root_module = layer.module,
                .test_runner = .{ .path = b.path("tools/test_runner.zig"), .mode = .simple },
            });
            step.dependOn(&tests.step);
            const run = modules.run_here(b, tests);
            run.addArgs(&.{ "--module", layer.name, "--ledger" });
            _ = run.addOutputFileArg("tests");
            if (harness.only) |text| run.addArgs(&.{ "--only", text });
            run_step.dependOn(&run.step);
        }
    }

    fn create_public(
        harness: *Harness,
        optimize: Optimize,
        imports: []const Module.Import,
    ) *Module {
        const options = harness.b.addOptions();
        options.addOption([]const u8, "version", manifest.version);
        const root = harness.b.path("src/gpuzi.zig");
        const module = harness.create_module(root, optimize, imports);
        module.addImport("options", options.createModule());
        return module;
    }

    pub fn add_test(harness: *Harness, step: *Step, name: []const u8, module: *Module) void {
        const b = harness.b;
        const is_short = module.optimize == .debug;
        if (is_short) _ = harness.has_test(harness.short, name);
        if (!harness.has_test(step, name)) return;
        const tests = b.addTest(.{
            .name = name,
            .root_module = module,
            .test_runner = .{ .path = b.path("tools/test_runner.zig"), .mode = .simple },
        });
        const run = modules.run_here(b, tests);
        run.addArgs(&.{ "--module", name, "--ledger" });
        harness.record(run.addOutputFileArg("tests"));
        if (harness.only) |text| run.addArgs(&.{ "--only", text });
        step.dependOn(&run.step);
        // They compile sooner. The other mode is for `ci`.
        if (is_short) harness.short.dependOn(&run.step);
    }

    /// The build and the program that runs the tests say so when something is wrong.
    pub fn add_own_checks(harness: *Harness) void {
        harness.add_runner_check();
        harness.add_module_check();
    }

    /// The build says no to a module that does not exist, also in a step that would run nothing.
    fn add_module_check(harness: *Harness) void {
        const b = harness.b;
        const run = b.addSystemCommand(&.{ b.graph.zig_exe, "build", "check-dashboard" });
        run.setCwd(b.path("."));
        run.addArgs(&.{ "-Dmodule=nobody", "--cache-dir" });
        _ = run.addOutputDirectoryArg("cache");
        run.has_side_effects = true;
        run.expectStdErrMatch("check-dashboard has no module called nobody");
        run.expectExitCode(1);
        harness.record_step(&run.step, "module_name");
        const step = b.step("check-module-name", "Ask for a module that does not exist");
        step.dependOn(&run.step);
    }

    /// A block without a name that fails is a failure, in the program that says so of all the rest.
    fn add_runner_check(harness: *Harness) void {
        const b = harness.b;
        const root = b.path("tests/unnamed_failure.zig");
        const tests = b.addTest(.{
            .name = "unnamed_failure",
            .root_module = harness.create_module(root, .debug, &.{}),
            .test_runner = .{ .path = b.path("tools/test_runner.zig"), .mode = .simple },
        });
        const run = modules.run_here(b, tests);
        run.addArgs(&.{ "--module", "case", "--ledger" });
        _ = run.addOutputFileArg("tests");
        run.expectStdErrMatch("FAIL case.unnamed_failure.test_0: TestUnexpectedResult");
        run.expectExitCode(1);
        harness.record_step(&run.step, "test_runner.unnamed_failure");
    }

    /// Builds tiny stand-ins for all layers, so the diagram is checked before the layers exist.
    pub fn add_layers(harness: *Harness) void {
        const stubs = harness.b.addWriteFiles();
        for (layers) |layer| {
            const allowed = harness.create_stub(stubs, layer, layer.imports);
            harness.record_step(&allowed.step, harness.b.fmt("layers.{s}", .{layer.name}));
        }
        const below = [_][]const u8{ "layout", "text", "scene", "core", "elements" };
        for (below) |name| {
            harness.add_forbidden(stubs, name, "platform");
            harness.add_forbidden(stubs, name, "gpu");
        }
        harness.add_forbidden(stubs, "stdx", "core");
        harness.add_forbidden(stubs, "layout", "core");
        harness.add_forbidden(stubs, "scene", "core");
        harness.add_forbidden(stubs, "core", "elements");
        harness.add_forbidden(stubs, "elements", "runtime");
    }

    pub fn add_forbidden(
        harness: *Harness,
        stubs: *Step.WriteFile,
        name: []const u8,
        import: []const u8,
    ) void {
        const b = harness.b;
        const layer = for (layers) |layer| {
            if (std.mem.eql(u8, layer.name, name)) break layer;
        } else @panic("unknown layer");
        const compile = harness.create_stub(stubs, layer, &.{import});
        compile.expect_errors = .{
            .contains = b.fmt(
                ":2:17: error: no module named '{s}' available within module 'root'",
                .{import},
            ),
        };
        harness.record_step(&compile.step, b.fmt("layers.{s}_{s}", .{ name, import }));
    }

    /// A module with the imports of `layer` whose code uses `wanted`.
    fn create_stub(
        harness: *Harness,
        stubs: *Step.WriteFile,
        layer: registry.Layer,
        wanted: []const []const u8,
    ) *Step.Compile {
        const b = harness.b;
        var text: []const u8 = "";
        var label: []const u8 = layer.name;
        for (wanted) |name| {
            text = b.fmt("{s}comptime {{\n    _ = @import(\"{s}\");\n}}\n", .{ text, name });
            label = b.fmt("{s}_{s}", .{ label, name });
        }
        const root = stubs.add(b.fmt("{s}.zig", .{label}), text);
        const module = harness.create_module(root, .debug, &.{});
        for (layer.imports) |name| {
            const empty = stubs.add(b.fmt("empty/{s}.zig", .{name}), "");
            module.addImport(name, harness.create_module(empty, .debug, &.{}));
        }
        return b.addObject(.{ .name = label, .root_module = module });
    }

    pub fn add_panics(harness: *Harness) void {
        const b = harness.b;
        for (std.enums.values(Optimize)) |optimize| {
            const imports = harness.create_layers(optimize, null);
            const root = b.path("tests/panics.zig");
            const program = b.addExecutable(.{
                .name = b.fmt("panics-{t}", .{optimize}),
                .root_module = harness.create_module(root, optimize, imports),
            });
            for (panics) |case| {
                const run = modules.run_here(b, program);
                run.addArg(case.name);
                run.expectStdErrMatch(case.message);
                run.addCheck(.{ .expect_term = .{ .signal = .ABRT } });
                harness.record_step(&run.step, b.fmt("panics.{s}@{t}", .{ case.name, optimize }));
            }
        }
    }

    /// Wrong uses that must not compile, each with an error that says what to change.
    pub fn add_compile_errors(harness: *Harness) void {
        const b = harness.b;
        for (mistakes) |case| {
            const imports = harness.create_layers(.debug, null);
            const root = b.path("tests/compile_errors.zig");
            const module = harness.create_module(root, .debug, imports);
            const options = b.addOptions();
            options.addOption([]const u8, "mistake", case.name);
            module.addImport("options", options.createModule());
            const compile = b.addObject(.{ .name = case.name, .root_module = module });
            if (case.message) |message| compile.expect_errors = .{ .contains = message };
            harness.record_step(&compile.step, b.fmt("compile_errors.{s}", .{case.name}));
        }
    }

    pub fn add_simulation(harness: *Harness) void {
        const b = harness.b;
        var digests: [2]LazyPath = undefined;
        for (&digests, [_]Optimize{ .debug, .safe }) |*digest, optimize| {
            const simulator = b.addExecutable(.{
                .name = "simulator",
                .root_module = harness.create_simulator(optimize, null, ""),
            });
            const run = modules.run_here(b, simulator);
            run.addArgs(&.{ "run", "--seeds", "200", "--digest" });
            digest.* = run.addOutputFileArg("digest");
            if (optimize == .debug) continue;

            const long = modules.run_here(b, simulator);
            // Ten million events of each system, because G2.1 asks for that many.
            long.addArgs(&.{ "run", "--seed", "1000", "--seeds", "10000" });
            long.addArgs(&.{ "--processes", "4", "--ledger" });
            harness.record(long.addOutputFileArg("simulation"));

            const few = modules.run_here(b, simulator);
            // With fewer, some system would not get to all of its situations.
            few.addArgs(&.{ "run", "--seed", "1", "--seeds", "300", "--processes", "4" });
            harness.short.dependOn(&few.step);

            const replay = modules.run_here(b, simulator);
            replay.has_side_effects = true;
            replay.addArgs(&.{ "replay", "tests/regressions", "--ledger" });
            harness.record(replay.addOutputFileArg("regressions"));

            const manual = modules.run_here(b, simulator);
            manual.addPassthruArgs();
            const help = "Run the simulator: -- run --seed 1 --seeds 1000 --events 1000";
            b.step("simulate", help).dependOn(&manual.step);
        }
        const same = modules.run_here(b, harness.create_tool("same"));
        for (digests) |digest| same.addFileArg(digest);
        same.addArgs(&.{ "--check", "simulation.same_in_both_modes", "--ledger" });
        harness.record(same.addOutputFileArg("same"));
    }

    /// For each fault, a simulator built on a broken copy of one layer, which must notice.
    pub fn add_faults(harness: *Harness) void {
        const b = harness.b;
        const mutate = harness.create_tool("mutate");
        const step = b.step("faults", "Try the faults, or with -Dfault only those with that name");
        for (faults, 0..) |fault, position| {
            if (!harness.shard.has(position)) {
                const name = b.fmt("fault.{s}\n", .{fault.name});
                harness.elsewhere.appendSlice(b.graph.arena, name) catch @panic("OOM");
                continue;
            }
            const directory = b.fmt("src/{s}", .{fault.layer});
            const change = modules.run_here(b, mutate);
            change.addFileArg(b.path(b.fmt("{s}/{s}", .{ directory, fault.file })));
            const changed = change.addOutputFileArg(fault.file);
            change.addArgs(&.{ fault.find, fault.replace });

            const copy = b.addWriteFiles();
            // It leaves out every file whose name ends like this one, so no other may. The rule
            // `stale_fault` of tidy looks at that.
            const excluded = [_][]const u8{fault.file};
            _ = copy.addCopyDirectory(b.path(directory), "", .{ .exclude_extensions = &excluded });
            _ = copy.addCopyFile(changed, fault.file);
            const root = copy.getDirectory().path(b, b.fmt("{s}.zig", .{fault.layer}));
            const replacement: modules.Replacement = .{ .layer = fault.layer, .root = root };
            const wanted = harness.fault orelse "";
            const is_wanted = std.mem.indexOf(u8, fault.name, wanted) != null;
            if (harness.create_app_with(fault, replacement)) |program| {
                const run = harness.expect_failure(program, fault);
                if (is_wanted) step.dependOn(&run.step);
                continue;
            }

            const simulator = b.addExecutable(.{
                .name = b.fmt("fault-{s}", .{fault.name}),
                .root_module = harness.create_simulator(.debug, replacement, fault.system),
            });
            const run = modules.run_here(b, simulator);
            run.addArgs(&.{ "expect-failure", "--system", fault.system });
            // It stops at the first seed that notices it, so only the rare ones take longer.
            run.addArgs(&.{ "--seeds", "10000" });
            run.addArgs(&.{ "--failure", fault.failure });
            run.addArgs(&.{ "--check", b.fmt("fault.{s}", .{fault.name}), "--ledger" });
            harness.record(run.addOutputFileArg("fault"));
            if (is_wanted) step.dependOn(&run.step);
        }
        if (step.dependencies.items.len > 0) return;
        const wanted = harness.fault orelse {
            step.dependOn(&b.addFail("this part has no faults").step);
            return;
        };
        step.dependOn(&b.addFail(b.fmt("no fault has {s} in its name", .{wanted})).step);
    }

    /// The example of a Mac, used in a real window that closes by itself.
    /// A program that uses gpuzi at random with a mistake inside, in the mode that compiles sooner.
    /// Null when it is for the simulator.
    fn create_app_with(
        harness: *Harness,
        fault: registry.Fault,
        replacement: modules.Replacement,
    ) ?*Step.Compile {
        const module = if (std.mem.eql(u8, fault.system, "misuse"))
            // A debug build stops at any view that is refused, and this describes them all the
            // time: there every mistake would be noticed, and also none.
            harness.create_misuse(.safe, replacement)
        else if (std.mem.eql(u8, fault.system, "text_area"))
            harness.create_text_area(.debug, replacement)
        else if (std.mem.startsWith(u8, fault.system, controls))
            harness.create_controls(.debug, replacement)
        else if (std.mem.startsWith(u8, fault.system, whole_app) or
            std.mem.startsWith(u8, fault.system, tight))
            harness.create_whole_app(.debug, replacement)
        else
            return null;
        const name = harness.b.fmt("fault-{s}", .{fault.name});
        return harness.b.addExecutable(.{ .name = name, .root_module = module });
    }

    fn expect_failure(
        harness: *Harness,
        program: *Step.Compile,
        fault: registry.Fault,
    ) *Step.Run {
        const b = harness.b;
        const run = modules.run_here(b, harness.create_tool("expect_failure"));
        run.addArgs(&.{ "--failure", fault.failure });
        run.addArgs(&.{ "--check", b.fmt("fault.{s}", .{fault.name}), "--ledger" });
        harness.record(run.addOutputFileArg("fault"));
        run.addArg("--");
        run.addArtifactArg(program);
        if (std.mem.startsWith(u8, fault.system, whole_app)) {
            run.addArgs(&.{ "--app", fault.system[whole_app.len..], "--seed", "1000" });
        }
        if (std.mem.startsWith(u8, fault.system, tight)) {
            run.addArgs(&.{ "--app", fault.system[tight.len..], "--room", "tight" });
        }
        if (std.mem.startsWith(u8, fault.system, controls)) {
            run.addArgs(&.{ "--only", fault.system[controls.len..] });
        }
        run.addArgs(&.{ "--seeds", "300" });
        return run;
    }

    pub fn add_window_check(harness: *Harness) void {
        const b = harness.b;
        const imports = harness.create_layers(.safe, null);
        const gpuzi: Module.Import = .{
            .name = "gpuzi",
            .module = harness.create_public(.safe, imports),
        };
        const view = b.path("examples/basket_view.zig");
        const stdx = for (imports) |import| {
            if (std.mem.eql(u8, import.name, "stdx")) break import;
        } else unreachable;
        const program = b.addExecutable(.{
            .name = "window-check",
            .root_module = harness.create_module(b.path("tests/macos/window_check.zig"), .safe, &.{
                gpuzi,
                stdx,
                .{ .name = "basket_view", .module = harness.create_module(view, .safe, &.{gpuzi}) },
            }),
        });
        const run = modules.run_here(b, program);
        run.has_side_effects = true;
        run.addPassthruArgs();
        const help = "Use the basket in a window of this Mac: -- DIRECTORY for its pictures";
        b.step("window-check", help).dependOn(&run.step);
    }

    /// A field of a Mac, written in with real keys of AppKit.
    pub fn add_text_check(harness: *Harness) void {
        const b = harness.b;
        const imports = harness.create_layers(.safe, null);
        const stdx = for (imports) |import| {
            if (std.mem.eql(u8, import.name, "stdx")) break import;
        } else unreachable;
        const program = b.addExecutable(.{
            .name = "text-check",
            .root_module = harness.create_module(b.path("tests/macos/text_check.zig"), .safe, &.{
                .{ .name = "gpuzi", .module = harness.create_public(.safe, imports) },
                stdx,
            }),
        });
        const run = modules.run_here(b, program);
        run.has_side_effects = true;
        const help = "Write in a field in a window of this Mac";
        b.step("text-check", help).dependOn(&run.step);
    }

    /// Something that only a window of a Mac can show. It closes by itself.
    pub fn add_mac_check(
        harness: *Harness,
        comptime name: []const u8,
        file: std.Build.LazyPath,
        comptime what: []const u8,
    ) void {
        const b = harness.b;
        const imports = harness.create_layers(.safe, null);
        const stdx = for (imports) |import| {
            if (std.mem.eql(u8, import.name, "stdx")) break import;
        } else unreachable;
        const program = b.addExecutable(.{
            .name = name ++ "-check",
            .root_module = harness.create_module(file, .safe, &.{
                .{ .name = "gpuzi", .module = harness.create_public(.safe, imports) },
                stdx,
            }),
        });
        const run = modules.run_here(b, program);
        run.has_side_effects = true;
        run.addPassthruArgs();
        const help = "Use " ++ what ++ " on this Mac: -- DIRECTORY of its own";
        b.step(name ++ "-check", help).dependOn(&run.step);
    }

    /// A driver in software, so that every machine gives the same picture.
    pub fn add_golden(harness: *Harness) void {
        const b = harness.b;
        const golden = b.addExecutable(.{
            .name = "golden",
            .root_module = harness.create_golden(.safe),
        });
        golden.root_module.link_libc = true;
        if (!modules.is_macos(harness.target)) golden.root_module.linkSystemLibrary("vulkan", .{});
        const check = modules.run_here(b, golden);
        // It depends on the installed driver and layer, which the build cannot see.
        check.has_side_effects = true;
        check.addArgs(&.{ "check", "tests/golden", "--device", "software", "--ledger" });
        harness.record(check.addOutputFileArg("golden"));

        const run = modules.run_here(b, golden);
        run.has_side_effects = true;
        run.addPassthruArgs();
        const help = "Compare with the reference images: -- check tests/golden --device software";
        b.step("golden", help).dependOn(&run.step);
    }

    /// The decoder of PNG against files of every kind, and damaged copies of them.
    pub fn add_images(harness: *Harness) void {
        const b = harness.b;
        const imports = harness.create_layers(.safe, null);
        const module = harness.create_module(b.path("tests/images/images.zig"), .safe, imports);
        const ledger = harness.create_module(b.path("tools/ledger.zig"), .safe, &.{});
        module.addImport("ledger", ledger);
        module.addAnonymousImport("png_suite_expected", .{
            .root_source_file = b.path("tests/png_suite/expected.zon"),
        });
        const samples = harness.create_module(b.path("tests/svg_samples.zig"), .safe, &.{});
        module.addImport("svg_samples", samples);
        module.addAnonymousImport("svg_cases", .{
            .root_source_file = b.path("tests/svg_cases.zon"),
        });
        const images = b.addExecutable(.{ .name = "images", .root_module = module });
        const check = modules.run_here(b, images);
        // PngSuite and others (ADR 0040). The build does not see what is in a directory.
        check.has_side_effects = true;
        check.addDirectoryArg(b.path("tests/png_suite"));
        check.addDirectoryArg(b.path("tests/photos"));
        check.addDirectoryArg(b.path("tests/profiles"));
        check.addArg("--ledger");
        harness.record(check.addOutputFileArg("images"));
        b.step("images", "Read image files of every kind, damaged ones and PngSuite")
            .dependOn(&check.step);
    }

    /// Animation in an app without a screen: replayed, and asleep when nothing moves (U5).
    pub fn add_animation(harness: *Harness) void {
        const b = harness.b;
        const imports = harness.create_layers(.safe, null);
        const root = b.path("tests/animation/animation.zig");
        const module = harness.create_module(root, .safe, imports);
        const ledger = harness.create_module(b.path("tools/ledger.zig"), .safe, &.{});
        module.addImport("ledger", ledger);
        const animation = b.addExecutable(.{ .name = "animation", .root_module = module });
        const check = modules.run_here(b, animation);
        check.addArg("--ledger");
        harness.record(check.addOutputFileArg("animation"));
        b.step("animation", "Check that animation replays and sleeps").dependOn(&check.step);
    }

    pub fn add_text_area(harness: *Harness) void {
        const b = harness.b;
        const module = harness.create_text_area(.safe, null);
        const program = b.addExecutable(.{ .name = "text_area", .root_module = module });
        const check = modules.run_here(b, program);
        check.addArg("--ledger");
        harness.record(check.addOutputFileArg("text_area"));
        b.step("text_area", "Check the text area with random keys against a model")
            .dependOn(&check.step);
    }

    fn create_text_area(
        harness: *Harness,
        optimize: Optimize,
        replacement: ?modules.Replacement,
    ) *Module {
        const b = harness.b;
        const imports = harness.create_layers(optimize, replacement);
        const root = b.path("tests/text_area/text_area.zig");
        const module = harness.create_module(root, optimize, imports);
        const ledger = harness.create_module(b.path("tools/ledger.zig"), optimize, &.{});
        module.addImport("ledger", ledger);
        return module;
    }

    /// The select, the slider and the menus, at random against a model of each one.
    pub fn add_controls(harness: *Harness) void {
        const b = harness.b;
        const program = b.addExecutable(.{
            .name = "controls",
            .root_module = harness.create_controls(.safe, null),
        });
        const check = modules.run_here(b, program);
        check.addArg("--ledger");
        harness.record(check.addOutputFileArg("controls"));
        const run = modules.run_here(b, program);
        run.addPassthruArgs();
        const help = "Use each control at random: -- --only menu --seed 1 --seeds 100";
        b.step("controls", help).dependOn(&run.step);
    }

    fn create_controls(
        harness: *Harness,
        optimize: Optimize,
        replacement: ?modules.Replacement,
    ) *Module {
        const b = harness.b;
        const imports = harness.create_layers(optimize, replacement);
        const ledger = harness.create_module(b.path("tools/ledger.zig"), optimize, &.{});
        return harness.create_module(b.path("tests/controls/controls.zig"), optimize, &.{
            .{ .name = "gpuzi", .module = harness.create_public(optimize, imports) },
            .{ .name = "ledger", .module = ledger },
        });
    }

    /// Whole apps, used at random, in both modes (ADR 0144).
    pub fn add_whole_app(harness: *Harness) void {
        const b = harness.b;
        const help = "Use whole apps at random: -- --app mixed --seed 1 --seeds 100";
        const step = b.step("whole-app", help);
        var digests: [2]LazyPath = undefined;
        for (&digests, [_]Optimize{ .debug, .safe }) |*digest, optimize| {
            const program = b.addExecutable(.{
                .name = b.fmt("whole-app-{t}", .{optimize}),
                .root_module = harness.create_whole_app(optimize, null),
            });
            const run = modules.run_here(b, program);
            run.addArg("--digest");
            digest.* = run.addOutputFileArg("digest");
            if (optimize == .debug) continue;
            // One process for each app, so that they run at once.
            for ([_][]const u8{ "gallery", "notes", "chat", "mixed" }) |app| {
                const long = modules.run_here(b, program);
                long.addArgs(&.{ "--app", app, "--seed", "1000", "--seeds", "400", "--ledger" });
                harness.record(long.addOutputFileArg(app));
                // The same with hardly any room (ADR 0146).
                const narrow = modules.run_here(b, program);
                narrow.addArgs(&.{ "--app", app, "--room", "tight", "--seed", "1000" });
                narrow.addArgs(&.{ "--seeds", "200", "--ledger" });
                harness.record(narrow.addOutputFileArg(app));
            }
            const manual = modules.run_here(b, program);
            manual.addPassthruArgs();
            step.dependOn(&manual.step);
        }
        const same = modules.run_here(b, harness.create_tool("same"));
        for (digests) |digest| same.addFileArg(digest);
        same.addArgs(&.{ "--check", "whole_app.same_in_both_modes", "--ledger" });
        harness.record(same.addOutputFileArg("same"));
    }

    /// Values that no app wants to say, in everything that it can say (ADR 0144).
    pub fn add_misuse(harness: *Harness) void {
        const b = harness.b;
        const program = b.addExecutable(.{
            .name = "misuse",
            .root_module = harness.create_misuse(.safe, null),
        });
        const check = modules.run_here(b, program);
        check.addArgs(&.{ "--seeds", "300", "--ledger" });
        harness.record(check.addOutputFileArg("misuse"));
        const manual = modules.run_here(b, program);
        manual.addPassthruArgs();
        const help = "Say absurd values to every part of the API: -- --seed 1 --seeds 100";
        b.step("misuse", help).dependOn(&manual.step);
    }

    fn create_misuse(
        harness: *Harness,
        optimize: Optimize,
        replacement: ?modules.Replacement,
    ) *Module {
        const b = harness.b;
        const imports = harness.create_layers(optimize, replacement);
        const module = harness.create_module(b.path("tests/misuse/misuse.zig"), optimize, imports);
        module.addImport("gpuzi", harness.create_public(optimize, imports));
        const ledger = harness.create_module(b.path("tools/ledger.zig"), optimize, &.{});
        module.addImport("ledger", ledger);
        modules.share_test_fonts(module, imports);
        return module;
    }

    fn create_whole_app(
        harness: *Harness,
        optimize: Optimize,
        replacement: ?modules.Replacement,
    ) *Module {
        const b = harness.b;
        const imports = harness.create_layers(optimize, replacement);
        const gpuzi = harness.create_public(optimize, imports);
        const root = b.path("tests/whole_app/whole_app.zig");
        const module = harness.create_module(root, optimize, imports);
        module.addImport("gpuzi", gpuzi);
        for ([_][]const u8{ "chat_view", "gallery_view", "notes_view" }) |name| {
            const view = b.path(b.fmt("examples/{s}.zig", .{name}));
            const with_gpuzi: []const Module.Import = &.{.{ .name = "gpuzi", .module = gpuzi }};
            module.addImport(name, harness.create_module(view, optimize, with_gpuzi));
        }
        const ledger = harness.create_module(b.path("tools/ledger.zig"), optimize, &.{});
        module.addImport("ledger", ledger);
        modules.share_test_fonts(module, imports);
        return module;
    }

    /// Two windows of one app, which share a counter (U9, ADR 0041).
    pub fn add_windows(harness: *Harness) void {
        const b = harness.b;
        const imports = harness.create_layers(.safe, null);
        const module = harness.create_module(b.path("tests/windows/windows.zig"), .safe, imports);
        modules.share_test_fonts(module, imports);
        const ledger = harness.create_module(b.path("tools/ledger.zig"), .safe, &.{});
        module.addImport("ledger", ledger);
        const program = b.addExecutable(.{ .name = "windows", .root_module = module });
        const check = modules.run_here(b, program);
        check.addArg("--ledger");
        harness.record(check.addOutputFileArg("windows"));
        b.step("windows-check", "Check that each window of an app hears its own input and rests")
            .dependOn(&check.step);
    }

    /// The gallery of phase 6 and the notes of phase 8, each one used with the keyboard alone and
    /// with the mouse alone.
    pub fn add_used_examples(harness: *Harness) void {
        harness.add_used("gallery", "Use the gallery with the keyboard alone and the mouse alone");
        harness.add_used("notes", "Use the notes with the keyboard alone and the mouse alone");
        harness.add_used("chat", "Use the chat with the keyboard alone and the mouse alone");
        const inspector = "tests/inspector/inspector.zig";
        harness.add_used_as("inspector", inspector, "chat", "Look at every element of the chat");
    }

    /// Other code for an app that is open: each library has another version of the same view (X3).
    pub fn add_reload(harness: *Harness) void {
        const b = harness.b;
        const Version = enum { first, second, third, other_state, other_behind, new_type };
        var libraries: [5]std.Build.LazyPath = undefined;
        const loaded = [_]Version{ .second, .third, .other_state, .other_behind, .new_type };
        for (loaded, &libraries) |each, *library| {
            const code = b.addLibrary(.{
                .name = b.fmt("reload-{t}", .{each}),
                .linkage = .dynamic,
                .root_module = harness.create_counted("tests/reload/code.zig", Version, each),
            });
            library.* = code.getEmittedBin();
        }
        const module = harness.create_counted("tests/reload/reload.zig", Version, .first);
        const ledger = harness.create_module(b.path("tools/ledger.zig"), .debug, &.{});
        module.addImport("ledger", ledger);
        const program = b.addExecutable(.{ .name = "reload-check", .root_module = module });
        const check = modules.run_here(b, program);
        for (libraries) |library| check.addFileArg(library);
        check.addArg("--ledger");
        harness.record(check.addOutputFileArg("reload"));
        b.step("reload-check", "Load other code in an app that is open").dependOn(&check.step);
    }

    /// Each one is compiled as if it were alone, and only in debug mode.
    fn create_counted(
        harness: *Harness,
        root: []const u8,
        comptime Version: type,
        version: Version,
    ) *Module {
        const b = harness.b;
        const imports = harness.create_layers(.debug, null);
        const gpuzi = harness.create_public(.debug, imports);
        const options = b.addOptions();
        options.addOption(Version, "version", version);
        const counted = harness.create_module(b.path("tests/reload/counted.zig"), .debug, &.{
            .{ .name = "gpuzi", .module = gpuzi },
            .{ .name = "version", .module = options.createModule() },
        });
        const module = harness.create_module(b.path(root), .debug, &.{
            .{ .name = "gpuzi", .module = gpuzi },
            .{ .name = "counted", .module = counted },
        });
        modules.share_test_fonts(module, imports);
        return module;
    }

    pub fn add_used(harness: *Harness, comptime name: []const u8, help: []const u8) void {
        harness.add_used_as(name, "tests/" ++ name ++ "/" ++ name ++ ".zig", name, help);
    }

    /// `example` is the one that is used.
    pub fn add_used_as(
        harness: *Harness,
        comptime name: []const u8,
        check_path: []const u8,
        comptime example: []const u8,
        help: []const u8,
    ) void {
        const b = harness.b;
        const imports = harness.create_layers(.safe, null);
        const gpuzi = harness.create_public(.safe, imports);
        const with_gpuzi: []const Module.Import = &.{.{ .name = "gpuzi", .module = gpuzi }};
        const view = b.path("examples/" ++ example ++ "_view.zig");
        const check_file = b.path(check_path);
        const module = harness.create_module(check_file, .safe, &.{
            .{ .name = "gpuzi", .module = gpuzi },
            .{
                .name = example ++ "_view",
                .module = harness.create_module(view, .safe, with_gpuzi),
            },
            .{
                .name = "stage",
                .module = harness.create_module(b.path("tests/stage.zig"), .safe, with_gpuzi),
            },
            .{
                .name = "ledger",
                .module = harness.create_module(b.path("tools/ledger.zig"), .safe, &.{}),
            },
        });
        modules.share_test_fonts(module, imports);
        const program = b.addExecutable(.{ .name = name ++ "-check", .root_module = module });
        const check = modules.run_here(b, program);
        check.addArg("--ledger");
        harness.record(check.addOutputFileArg(name));
        b.step(name ++ "-check", help).dependOn(&check.step);
    }

    pub fn add_portals(harness: *Harness) void {
        const b = harness.b;
        const imports = harness.create_layers(.safe, null);
        const gpuzi = harness.create_public(.safe, imports);
        const module = harness.create_module(b.path("tests/portals/portals.zig"), .safe, &.{
            .{ .name = "gpuzi", .module = gpuzi },
            .{
                .name = "stage",
                .module = harness.create_module(b.path("tests/stage.zig"), .safe, &.{
                    .{ .name = "gpuzi", .module = gpuzi },
                }),
            },
            .{
                .name = "ledger",
                .module = harness.create_module(b.path("tools/ledger.zig"), .safe, &.{}),
            },
        });
        harness.add_far_end(module, imports);
        const program = b.addExecutable(.{ .name = "portals-check", .root_module = module });
        const check = modules.run_here(b, program);
        check.addArg("--ledger");
        harness.record(check.addOutputFileArg("portals"));
        const help = "Ask a desktop of our own for files, links and notices";
        b.step("portals-check", help).dependOn(&check.step);
    }

    /// Pictures from one app to another (U21).
    pub fn add_clipboard(harness: *Harness) void {
        const b = harness.b;
        const imports = harness.create_layers(.safe, null);
        const gpuzi = harness.create_public(.safe, imports);
        const stage = harness.create_module(b.path("tests/stage.zig"), .safe, &.{
            .{ .name = "gpuzi", .module = gpuzi },
        });
        const ledger = harness.create_module(b.path("tools/ledger.zig"), .safe, &.{});
        const module = harness.create_module(b.path("tests/clipboard/clipboard.zig"), .safe, &.{
            .{ .name = "gpuzi", .module = gpuzi },
            .{ .name = "stage", .module = stage },
            .{ .name = "ledger", .module = ledger },
        });
        const program = b.addExecutable(.{ .name = "clipboard-check", .root_module = module });
        const check = modules.run_here(b, program);
        check.addArg("--ledger");
        harness.record(check.addOutputFileArg("clipboard"));
        const help = "Copy and paste pictures between two apps";
        b.step("clipboard-check", help).dependOn(&check.step);
    }

    /// Two apps, and a desktop of our own between them (U8).
    pub fn add_dragging(harness: *Harness) void {
        const b = harness.b;
        const imports = harness.create_layers(.safe, null);
        const gpuzi = harness.create_public(.safe, imports);
        const stage = harness.create_module(b.path("tests/stage.zig"), .safe, &.{
            .{ .name = "gpuzi", .module = gpuzi },
        });
        const ledger = harness.create_module(b.path("tools/ledger.zig"), .safe, &.{});
        const module = harness.create_module(b.path("tests/dragging/dragging.zig"), .safe, &.{
            .{ .name = "gpuzi", .module = gpuzi },
            .{ .name = "stage", .module = stage },
            .{ .name = "ledger", .module = ledger },
        });
        for (imports) |layer| {
            if (std.mem.eql(u8, layer.name, "platform")) module.addImport("platform", layer.module);
        }
        const program = b.addExecutable(.{ .name = "dragging-check", .root_module = module });
        const check = modules.run_here(b, program);
        check.addArg("--ledger");
        harness.record(check.addOutputFileArg("dragging"));
        const help = "Drag files and texts between two apps";
        b.step("dragging-check", help).dependOn(&check.step);
    }

    /// For a check that is the other end of a bus of the app.
    pub fn add_far_end(harness: *Harness, module: *Module, imports: []const Module.Import) void {
        const platform = for (imports) |layer| {
            if (std.mem.eql(u8, layer.name, "platform")) break layer.module;
        } else unreachable;
        module.addImport("platform", platform);
        const far_end = harness.b.path("tests/far_end.zig");
        module.addImport("far_end", harness.create_module(far_end, .safe, &.{
            .{ .name = "platform", .module = platform },
        }));
    }

    /// All that an app can name, against what was written down (R7).
    pub fn add_api(harness: *Harness) void {
        const b = harness.b;
        const imports = harness.create_layers(.safe, null);
        const ledger = b.path("tools/ledger.zig");
        const module = harness.create_module(b.path("tests/api/api.zig"), .safe, &.{
            .{ .name = "gpuzi", .module = harness.create_public(.safe, imports) },
            .{ .name = "ledger", .module = harness.create_module(ledger, .safe, &.{}) },
        });
        const program = b.addExecutable(.{ .name = "api", .root_module = module });
        const check = modules.run_here(b, program);
        check.addFileArg(b.path("docs/api.txt"));
        check.addArg("--ledger");
        harness.record(check.addOutputFileArg("api"));
        harness.short.dependOn(&check.step);
        const by_hand = modules.run_here(b, program);
        by_hand.addArg("docs/api.txt");
        by_hand.has_side_effects = true;
        by_hand.addPassthruArgs();
        const help = "Compare the interface with docs/api.txt: -- --write keeps the new one";
        b.step("api", help).dependOn(&by_hand.step);
    }

    /// The gallery, read and used by a screen reader of our own (U18).
    pub fn add_accessibility(harness: *Harness) void {
        const b = harness.b;
        const imports = harness.create_layers(.safe, null);
        const gpuzi = harness.create_public(.safe, imports);
        const with_gpuzi: []const Module.Import = &.{.{ .name = "gpuzi", .module = gpuzi }};
        const view = b.path("examples/gallery_view.zig");
        const stage = b.path("tests/stage.zig");
        const ledger = b.path("tools/ledger.zig");
        const check_file = b.path("tests/accessibility/accessibility.zig");
        const module = harness.create_module(check_file, .safe, &.{
            .{ .name = "gpuzi", .module = gpuzi },
            .{ .name = "gallery_view", .module = harness.create_module(view, .safe, with_gpuzi) },
            .{ .name = "stage", .module = harness.create_module(stage, .safe, with_gpuzi) },
            .{ .name = "ledger", .module = harness.create_module(ledger, .safe, &.{}) },
        });
        modules.share_test_fonts(module, imports);
        harness.add_far_end(module, imports);
        const program = b.addExecutable(.{ .name = "accessibility-check", .root_module = module });
        const check = modules.run_here(b, program);
        check.addArg("--ledger");
        harness.record(check.addOutputFileArg("accessibility"));
        const help = "Read and use the gallery as a screen reader does";
        b.step("accessibility-check", help).dependOn(&check.step);
    }

    fn create_golden(harness: *Harness, optimize: Optimize) *Module {
        const b = harness.b;
        const imports = harness.create_layers(optimize, null);
        const on_mac = modules.is_macos(harness.target);
        const root = if (on_mac) "tests/golden/golden_macos.zig" else "tests/golden/golden.zig";
        const module = harness.create_module(b.path(root), optimize, imports);
        if (!on_mac) module.addImport("vulkan", modules.vulkan_bindings(b));
        modules.share_test_fonts(module, imports);
        const ledger = harness.create_module(b.path("tools/ledger.zig"), optimize, &.{});
        module.addImport("ledger", ledger);
        // The gallery of phase 6, which is written with the public module.
        const gpuzi = harness.create_public(optimize, imports);
        module.addImport("gpuzi", gpuzi);
        const view = harness.create_module(b.path("examples/gallery_view.zig"), optimize, &.{
            .{ .name = "gpuzi", .module = gpuzi },
        });
        module.addImport("gallery_view", view);
        // And the notes of phase 8.
        const notes = harness.create_module(b.path("examples/notes_view.zig"), optimize, &.{
            .{ .name = "gpuzi", .module = gpuzi },
        });
        module.addImport("notes_view", notes);
        // And the chat of phase 10.
        const chat = harness.create_module(b.path("examples/chat_view.zig"), optimize, &.{
            .{ .name = "gpuzi", .module = gpuzi },
        });
        module.addImport("chat_view", chat);
        const samples = harness.create_module(b.path("tests/svg_samples.zig"), optimize, &.{});
        module.addImport("svg_samples", samples);
        const photos = harness.create_module(b.path("tests/photo_samples.zig"), optimize, &.{});
        module.addImport("photo_samples", photos);
        return module;
    }

    /// Compares the layout with the one of a browser, in the cases of somebody else.
    pub fn add_taffy(harness: *Harness) void {
        const b = harness.b;
        const taffy = b.addExecutable(.{
            .name = "taffy",
            .root_module = harness.create_taffy(.safe),
        });
        const check = modules.run_here(b, taffy);
        for ([_][]const u8{ "cases", "left_out", "exact" }) |name| {
            check.addFileArg(b.path(b.fmt("tests/taffy/{s}.zon", .{name})));
        }
        check.addArg("--ledger");
        harness.record(check.addOutputFileArg("taffy"));
        b.step("taffy", "Compare the layout with the cases of Taffy").dependOn(&check.step);

        const update = modules.run_here(b, harness.create_tool("taffy_cases"));
        update.has_side_effects = true;
        update.addPassthruArgs();
        const help = "Write the cases of Taffy again: -- DIRECTORY, with its repository";
        b.step("taffy-cases", help).dependOn(&update.step);
    }

    fn create_taffy(harness: *Harness, optimize: Optimize) *Module {
        const b = harness.b;
        const imports = harness.create_layers(optimize, null);
        const module = harness.create_module(b.path("tests/taffy/taffy.zig"), optimize, imports);
        const tools = [_][]const u8{ "ledger", "taffy_format" };
        for (tools) |name| {
            const root = b.path(b.fmt("tools/{s}.zig", .{name}));
            module.addImport(name, harness.create_module(root, optimize, &.{}));
        }
        return module;
    }

    /// Everything that Unicode publishes to test its rules, and the tables made from its files.
    pub fn add_unicode(harness: *Harness) void {
        const b = harness.b;
        const data = b.path("tests/unicode/data");
        const root = b.path("tests/unicode/conformance.zig");
        const imports = harness.create_layers(.safe, null);
        const conformance = b.addExecutable(.{
            .name = "conformance",
            .root_module = harness.create_module(root, .safe, imports),
        });
        modules.share_test_fonts(conformance.root_module, imports);
        for ([_][]const u8{ "gzip", "ledger" }) |name| {
            const path = b.path(b.fmt("tools/{s}.zig", .{name}));
            conformance.root_module.addImport(name, harness.create_module(path, .safe, &.{}));
        }
        const check = modules.run_here(b, conformance);
        // The build sees the name of the directory, not what is in it.
        check.has_side_effects = true;
        check.addDirectoryArg(data);
        check.addArg("--ledger");
        harness.record(check.addOutputFileArg("unicode"));
        const step = b.step("unicode", "Run the official tests of Unicode and check its tables");
        step.dependOn(&check.step);

        const tool = harness.create_tool("unicode_tables");
        const properties = b.path("src/text/properties.zig");
        const imported = harness.create_module(properties, .safe, &.{});
        tool.root_module.addImport("properties", imported);
        const make = modules.run_here(b, tool);
        make.has_side_effects = true;
        make.addDirectoryArg(data);
        const name = "src/text/unicode_tables.zig";
        const made = make.addOutputFileArg("unicode_tables.zig");
        const same = modules.run_here(b, harness.create_tool("same"));
        same.addFileArg(made);
        same.addFileArg(b.path(name));
        same.addArgs(&.{ "--check", "text.unicode_tables", "--ledger" });
        harness.record(same.addOutputFileArg("same"));
        step.dependOn(&same.step);
        const update = b.addUpdateSourceFiles();
        update.addCopyFileToSource(made, name);
        b.step("unicode-tables", "Make the tables of Unicode again").dependOn(&update.step);
    }

    /// The examples that test themselves, without a desktop.
    pub fn add_example_checks(harness: *Harness) void {
        const b = harness.b;
        const imports = harness.create_layers(.safe, null);
        const gpuzi: Module.Import = .{
            .name = "gpuzi",
            .module = harness.create_public(.safe, imports),
        };
        const program = b.addExecutable(.{
            .name = "bar-check",
            .root_module = harness.create_module(b.path("examples/bar.zig"), .safe, &.{gpuzi}),
        });
        const run = modules.run_here(b, program);
        run.addArg("--check");
        run.addFileArg(b.path("tests/fonts/latin.ttf"));
        run.expectExitCode(0);
        harness.record_step(&run.step, "examples.bar");
        const step = b.step("check-examples", "Run the examples that test themselves");
        step.dependOn(&run.step);
        const view = b.path("examples/bar_view.zig");
        harness.add_test(step, "bar", harness.create_module(view, .safe, &.{gpuzi}));
        const basket = b.path("examples/basket_view.zig");
        harness.add_test(step, "basket", harness.create_module(basket, .safe, &.{gpuzi}));
        const book = b.path("examples/notes_book.zig");
        for ([_]Optimize{ .debug, .safe }) |optimize| {
            harness.add_test(step, "notes_book", harness.create_module(book, optimize, &.{}));
        }
    }

    /// Uses each program of the guide without a desktop, and looks for the code that the documents
    /// show in the files that it comes from.
    pub fn add_guide(harness: *Harness) void {
        const b = harness.b;
        const step = b.step("check-guide", "Use the programs of docs/guide and check its code");
        const documents = modules.run_here(b, harness.create_tool("guide"));
        documents.addArgs(&.{ "docs/guide", "README.md" });
        documents.has_side_effects = true;
        documents.expectExitCode(0);
        harness.record_step(&documents.step, "guide");
        step.dependOn(&documents.step);
        harness.examples.dependOn(&documents.step);
        // As an app is while somebody writes it, with what only a debug build looks at.
        harness.add_guide_programs(step, .debug);
        const help = "The programs of docs/guide as an app is when others use it";
        harness.add_guide_programs(b.step("check-guide-safe", help), .safe);
    }

    fn add_guide_programs(harness: *Harness, step: *Step, optimize: Optimize) void {
        const gpuzi: Module.Import = .{
            .name = "gpuzi",
            .module = harness.create_public(optimize, harness.create_layers(optimize, null)),
        };
        for (examples.guide_examples) |each| {
            const root = harness.b.path(each.root);
            harness.add_test(step, each.name, harness.create_module(root, optimize, &.{gpuzi}));
        }
    }

    /// The search tool of G4.1, used only with keys.
    pub fn add_search_check(harness: *Harness) void {
        const b = harness.b;
        const gpuzi: Module.Import = .{
            .name = "gpuzi",
            .module = harness.create_public(.safe, harness.create_layers(.safe, null)),
        };
        const program = b.addExecutable(.{
            .name = "search-check",
            .root_module = harness.create_module(b.path("examples/search.zig"), .safe, &.{gpuzi}),
        });
        const run = modules.run_here(b, program);
        run.addArg("--check");
        run.addFileArg(b.path("tests/fonts/latin.ttf"));
        run.expectExitCode(0);
        harness.record_step(&run.step, "examples.search.keyboard_only");
    }

    /// Copies only the published files next to a small project, and builds that project.
    pub fn add_external_consumer(harness: *Harness) void {
        const b = harness.b;
        const files = b.addWriteFiles();
        inline for (manifest.paths) |path| {
            const is_file = std.mem.eql(u8, path, "LICENSE") or
                std.mem.indexOfScalar(u8, path, '.') != null;
            if (is_file) {
                _ = files.addCopyFile(b.path(path), "package/" ++ path);
            } else {
                _ = files.addCopyDirectory(b.path(path), "package/" ++ path, .{});
            }
        }
        _ = files.addCopyDirectory(b.path("tests/external_consumer"), "consumer", .{});
        _ = files.addCopyFile(b.path("tests/fonts/latin.ttf"), "consumer/src/font.ttf");
        const run = b.addSystemCommand(&.{ b.graph.zig_exe, "build", "--cache-dir" });
        run.setCwd(files.getDirectory().path(b, "consumer"));
        _ = run.addOutputDirectoryArg("cache");
        run.has_side_effects = true;
        run.expectExitCode(0);
        harness.record_step(&run.step, "external_consumer");
        harness.record_step(&run.step, "external_consumer.counter");
    }

    /// Not a check: how long things take depends on the computer and on what else it does.
    pub fn add_measurements(harness: *Harness) void {
        const b = harness.b;
        for (examples.measurements_all) |tool| {
            const imports = harness.create_layers(.fast, null);
            const module = harness.create_module(b.path(tool.root), .fast, imports);
            modules.share_test_fonts(module, imports);
            // It uses the search tool, which only sees what any app sees.
            const search = harness.create_module(b.path("examples/search.zig"), .fast, &.{.{
                .name = "gpuzi",
                .module = harness.create_public(.fast, imports),
            }});
            module.addImport("search", search);
            const dashboard = harness.create_module(b.path("bench/dashboard.zig"), .fast, &.{.{
                .name = "gpuzi",
                .module = harness.create_public(.fast, imports),
            }});
            module.addImport("dashboard", dashboard);
            const chat = harness.create_module(b.path("examples/chat_view.zig"), .fast, &.{.{
                .name = "gpuzi",
                .module = harness.create_public(.fast, imports),
            }});
            module.addImport("chat", chat);
            const notes = harness.create_module(b.path("examples/notes_view.zig"), .fast, &.{.{
                .name = "gpuzi",
                .module = harness.create_public(.fast, imports),
            }});
            module.addImport("notes", notes);
            const ledger = harness.create_module(b.path("tools/ledger.zig"), .fast, &.{});
            module.addImport("ledger", ledger);
            const measure = b.addExecutable(.{ .name = tool.name, .root_module = module });
            // Only looked at, not written: nobody runs these for months.
            const looked_at = b.addExecutable(.{ .name = tool.name, .root_module = module });
            harness.examples.dependOn(&looked_at.step);
            const run = modules.run_here(b, measure);
            run.has_side_effects = true;
            run.addPassthruArgs();
            b.step(tool.name, tool.help).dependOn(&run.step);
            if (!std.mem.eql(u8, tool.name, examples.measure_long)) continue;
            // The only one with limits that a computer can tell by itself.
            const check = modules.run_here(b, measure);
            check.addArg("--ledger");
            harness.record(check.addOutputFileArg("measure-long"));
        }
    }

    /// The app of gui-bench, which compares frameworks. Always as fast as it can be.
    /// What things cost, counted and not timed, so any computer can say it.
    pub fn add_limits(harness: *Harness) void {
        const b = harness.b;
        // The processor decides which instructions there are, so all of them get the oldest ones.
        const target = b.resolveTargetQuery(.{ .cpu_model = .baseline });
        const imports = modules.create_all_layers(b, .{
            .target = target,
            .optimize = .fast,
            .with_tests = true,
            .has_own_text = harness.has_own_text,
        });
        const module = harness.create_module(b.path("tools/limits.zig"), .fast, imports);
        modules.share_test_fonts(module, imports);
        const gpuzi = harness.create_public(.fast, imports);
        const app = harness.create_module(b.path("bench/dashboard.zig"), .fast, &.{
            .{ .name = "gpuzi", .module = gpuzi },
        });
        const written = harness.create_module(b.path("tools/ledger.zig"), .fast, &.{});
        for ([_]*Module{ module, gpuzi, app, written }) |each| each.resolved_target = target;
        module.addImport("dashboard", app);
        module.addImport("ledger", written);
        module.addAnonymousImport("limits", .{ .root_source_file = b.path("tests/limits.zon") });
        const program = b.addExecutable(.{ .name = "limits", .root_module = module });
        const check = modules.run_here(b, program);
        check.addArg("--ledger");
        harness.record(check.addOutputFileArg("limits"));
        const step = b.step("limits", "Count what the app of gui-bench costs: -- --write FILE");
        const run = modules.run_here(b, program);
        run.has_side_effects = true;
        run.addPassthruArgs();
        step.dependOn(&run.step);
    }

    /// What each thing costs with eight times the content, also counted.
    pub fn add_growth(harness: *Harness) void {
        const b = harness.b;
        const imports = harness.create_layers(.fast, null);
        const written = harness.create_module(b.path("tools/ledger.zig"), .fast, &.{});
        const counter = harness.create_module(b.path("tools/instructions.zig"), .fast, &.{});
        const module = harness.create_module(b.path("tests/growth/growth.zig"), .fast, &.{
            .{ .name = "gpuzi", .module = harness.create_public(.fast, imports) },
            .{ .name = "ledger", .module = written },
            .{ .name = "instructions", .module = counter },
        });
        for (imports) |each| if (std.mem.eql(u8, each.name, "scene")) {
            module.addImport(each.name, each.module);
        };
        modules.share_test_fonts(module, imports);
        const program = b.addExecutable(.{ .name = "growth", .root_module = module });
        const check = modules.run_here(b, program);
        check.addArg("--ledger");
        harness.record(check.addOutputFileArg("growth"));
        const run = modules.run_here(b, program);
        run.addPassthruArgs();
        const help = "Compare what things cost with more content: -- --only TEXT";
        b.step("growth", help).dependOn(&run.step);
    }

    pub fn add_comparison(harness: *Harness) void {
        const b = harness.b;
        const program = b.addExecutable(.{
            .name = "gpuzi-bench",
            .root_module = harness.create_dashboard(.fast),
        });
        const run = modules.run_here(b, program);
        run.addPassthruArgs();
        b.step("dashboard", "Open the app of gui-bench: -- --scenario list --rows 1000")
            .dependOn(&run.step);
        b.step("dashboard-app", "Build the app of gui-bench into zig-out/bin")
            .dependOn(&b.addInstallArtifact(program, .{}).step);
        const step = b.step("check-dashboard", "Test the app of gui-bench");
        harness.add_test(step, "dashboard", harness.create_dashboard(.safe));
    }

    fn create_dashboard(harness: *Harness, optimize: Optimize) *Module {
        const imports = harness.create_layers(optimize, null);
        return harness.create_module(harness.b.path("bench/dashboard.zig"), optimize, &.{.{
            .name = "gpuzi",
            .module = harness.create_public(optimize, imports),
        }});
    }

    pub fn add_plan(harness: *Harness) void {
        const b = harness.b;
        const plan = harness.create_tool("plan");
        const digest = modules.run_here(b, plan);
        digest.addArg("digest");
        digest.has_side_effects = true;
        digest.stdio = .inherit;
        b.step("source-digest", "Identify the current source").dependOn(&digest.step);

        const Command = struct { name: []const u8, step: []const u8, help: []const u8 };
        const commands = [_]Command{
            .{ .name = "verify", .step = "ci", .help = "Run every check, as before `main`" },
            .{ .name = "release", .step = "release", .help = "List what 1.0 still needs" },
        };
        for (commands) |command| {
            const run = modules.run_here(b, plan);
            run.addArg(command.name);
            for (harness.checks.items) |ledger| {
                run.addArg("--ledger");
                run.addFileArg(ledger);
            }
            if (harness.elsewhere.items.len > 0) {
                run.addArg("--elsewhere");
                run.addFileArg(b.addWriteFiles().add("elsewhere", harness.elsewhere.items));
            }
            run.has_side_effects = true;
            run.stdio = .inherit;
            const step = b.step(command.step, command.help);
            step.dependOn(&run.step);
            if (std.mem.eql(u8, command.step, "ci")) {
                step.dependOn(harness.examples);
                b.default_step = step;
            }
        }
    }
};
