const std = @import("std");
const builtin = @import("builtin");

const zon = @import("build.zig.zon");

/// The only Zig release shed builds with. See "Zig version" in PORTING.md.
const zig_version = "0.17.1";

comptime {
    const wanted = std.SemanticVersion.parse(zig_version) catch unreachable;
    if (builtin.zig_version.order(wanted) != .eq) {
        @compileError("shed needs Zig " ++ zig_version ++ ", found " ++ builtin.zig_version_string);
    }
}

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});

    const libyaml = addLibyaml(b, target, optimize);

    const yaml_c = b.addTranslateC(.{
        .root_source_file = libyaml.source.path("include/yaml.h"),
        .target = target,
        .optimize = optimize,
    });

    const exe_module = b.createModule(.{
        .root_source_file = b.path("src/main.zig"),
        .target = target,
        .optimize = optimize,
        .link_libc = true,
        .imports = &.{
            .{ .name = "yaml_c", .module = yaml_c.createModule() },
            .{ .name = "build_info", .module = addBuildInfo(b) },
            .{ .name = "clap", .module = b.dependency("clap", .{}).module("clap") },
        },
    });
    exe_module.linkLibrary(libyaml.library);

    const exe = b.addExecutable(.{
        .name = "shed",
        .root_module = exe_module,
    });
    b.installArtifact(exe);

    const run_cmd = b.addRunArtifact(exe);
    run_cmd.step.dependOn(b.getInstallStep());
    run_cmd.addPassthruArgs();
    b.step("run", "Run shed").dependOn(&run_cmd.step);

    const test_filters = b.option(
        []const []const u8,
        "test-filter",
        "Run only the tests whose name contains this text",
    ) orelse &.{};
    const exe_tests = b.addTest(.{
        .root_module = exe_module,
        .filters = test_filters,
    });
    b.step("test", "Run unit tests").dependOn(&b.addRunArtifact(exe_tests).step);
}

const Libyaml = struct {
    library: *std.Build.Step.Compile,
    /// The libyaml source tree.
    source: *std.Build.Dependency,
};

/// Compiles libyaml from source into a static library.
fn addLibyaml(
    b: *std.Build,
    target: std.Build.ResolvedTarget,
    optimize: std.builtin.OptimizeMode,
) Libyaml {
    const source = b.dependency("libyaml", .{});

    const module = b.createModule(.{
        .target = target,
        .optimize = optimize,
        .link_libc = true,
    });
    module.addIncludePath(source.path("include"));
    // libyaml takes its version from config.h, which its CMake and autotools
    // builds generate. Pass the same values as macros instead.
    module.addCMacro("YAML_VERSION_MAJOR", "0");
    module.addCMacro("YAML_VERSION_MINOR", "2");
    module.addCMacro("YAML_VERSION_PATCH", "7");
    module.addCMacro("YAML_VERSION_STRING", "\"0.2.7\"");
    module.addCSourceFiles(.{
        .root = source.path("src"),
        .files = &.{
            "api.c",
            "dumper.c",
            "emitter.c",
            "loader.c",
            "parser.c",
            "reader.c",
            "scanner.c",
            "writer.c",
        },
    });

    const library = b.addLibrary(.{
        .name = "yaml",
        .root_module = module,
    });
    return .{ .library = library, .source = source };
}

/// A module whose `version` holds what `shed --version` prints. A program in
/// build/version.zig computes it when the build runs, not when build.zig runs,
/// so build.zig stays cached.
fn addBuildInfo(b: *std.Build) *std.Build.Module {
    const program = b.addExecutable(.{
        .name = "version",
        .root_module = b.createModule(.{
            .root_source_file = b.path("build/version.zig"),
            .target = b.graph.host,
        }),
    });

    const run = b.addRunArtifact(program);
    // `git describe --dirty` depends on every tracked file, so run it on
    // every build. The compiler skips shed when the output stays the same.
    run.has_side_effects = true;
    run.addDirectoryArg(b.path("."));
    run.addArg(zon.version);
    const output = run.addOutputFileArg("build_info.zig");

    return b.createModule(.{ .root_source_file = output });
}
