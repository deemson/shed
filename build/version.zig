//! Writes a Zig file that holds the version `shed --version` prints:
//! `git describe` without its leading `v`, or the version in build.zig.zon
//! when git or the repository is missing.
//!
//! Usage: version <repository dir> <build.zig.zon version> <output file>

const std = @import("std");

pub fn main(init: std.process.Init) !void {
    const args = try init.minimal.args.toSlice(init.arena.allocator());
    if (args.len != 4) return error.Usage;
    const repository = args[1];
    const fallback = args[2];
    const output = args[3];

    const allocator = init.arena.allocator();
    const version = describe(allocator, init.io, repository, fallback);
    const source = try std.fmt.allocPrint(allocator, "pub const version = \"{s}\";\n", .{version});
    try std.Io.Dir.cwd().writeFile(init.io, .{ .sub_path = output, .data = source });
}

fn describe(allocator: std.mem.Allocator, io: std.Io, repository: []const u8, fallback: []const u8) []const u8 {
    const result = std.process.run(allocator, io, .{
        .argv = &.{ "git", "describe", "--tags", "--match", "v[0-9]*", "--always", "--dirty" },
        .cwd = .{ .path = repository },
    }) catch return fallback;
    if (!result.term.success()) return fallback;

    const description = std.mem.trim(u8, result.stdout, " \t\r\n");
    if (description.len == 0) return fallback;
    if (std.mem.startsWith(u8, description, "v")) return description[1..];
    return std.fmt.allocPrint(allocator, "{s}-0-g{s}", .{ fallback, description }) catch fallback;
}
