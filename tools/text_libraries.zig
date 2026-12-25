//! Compiles the libraries of ADR 0015 from their own source, which is only downloaded for that: for
//! Windows, which does not bring them, and for an app that goes to Macs without Homebrew.

const std = @import("std");

const LazyPath = std.Build.LazyPath;
const Module = std.Build.Module;
const Step = std.Build.Step;

pub const TextLibraries = struct {
    library: *Step.Compile,
    /// Where the headers are that `src/text/libraries.h` includes.
    headers: [2]LazyPath,
};

/// Null while their source is on its way: the build starts again when it is here.
pub fn create(b: *std.Build, target: std.Build.ResolvedTarget) ?TextLibraries {
    const freetype = b.lazyDependency("freetype", .{});
    const harfbuzz = b.lazyDependency("harfbuzz", .{});
    const drawing = freetype orelse return null;
    const shaping = harfbuzz orelse return null;
    const module = b.createModule(.{
        .target = target,
        // They are tested by who makes them, and are slow without it.
        .optimize = .fast,
        .link_libc = true,
        .link_libcpp = true,
    });
    const headers = [_]LazyPath{ drawing.path("include"), shaping.path("src") };
    for (headers) |folder| module.addIncludePath(folder);
    module.addCSourceFiles(.{
        .root = drawing.path("src"),
        .files = &freetype_files,
        .flags = &.{ "-DFT2_BUILD_LIBRARY", "-fno-sanitize=all" },
    });
    module.addCSourceFiles(.{
        .root = shaping.path("src"),
        .files = &.{"harfbuzz.cc"},
        .flags = &.{
            "-std=c++17",              "-fno-exceptions",   "-fno-rtti",
            "-fno-threadsafe-statics", "-fno-sanitize=all",
        },
    });
    return .{
        .library = b.addLibrary(.{ .name = "gpuzi-text", .root_module = module }),
        .headers = headers,
    };
}

/// Each one includes the others of its folder. `ftmodule.h` names all of these modules.
const freetype_files = [_][]const u8{
    "autofit/autofit.c",   "base/ftbase.c",     "base/ftbitmap.c",   "base/ftdebug.c",
    "base/ftglyph.c",      "base/ftinit.c",     "base/ftmm.c",       "base/ftsystem.c",
    "bdf/bdf.c",           "cff/cff.c",         "cid/type1cid.c",    "gzip/ftgzip.c",
    "lzw/ftlzw.c",         "pcf/pcf.c",         "pfr/pfr.c",         "psaux/psaux.c",
    "pshinter/pshinter.c", "psnames/psnames.c", "raster/raster.c",   "sdf/sdf.c",
    "sfnt/sfnt.c",         "smooth/smooth.c",   "svg/svg.c",         "truetype/truetype.c",
    "type1/type1.c",       "type42/type42.c",   "winfonts/winfnt.c",
};
