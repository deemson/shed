const std = @import("std");
const build_info = @import("build_info");
const yaml_c = @import("yaml_c");
const cli = @import("cli.zig");

pub fn main(init: std.process.Init) !u8 {
    const command = cli.parse(init.io, init.arena.allocator(), init.minimal.args) catch |err| switch (err) {
        error.Usage => return 2,
        else => |e| return e,
    } orelse return 0;

    switch (command) {
        .sync => |sync| std.debug.print("{any}\n", .{sync}),
        .manifest_schema => std.debug.print("manifest schema\n", .{}),
    }
    return 0;
}

test "libyaml is linked" {
    try std.testing.expectEqualStrings("0.2.7", std.mem.span(yaml_c.yaml_get_version_string()));
}

test {
    _ = @import("cli.zig");
    _ = @import("execution.zig");
    _ = @import("execution/execute.zig");
    _ = @import("manifest.zig");
    _ = @import("manifest/resolve.zig");
    _ = @import("manifest/yaml.zig");
    _ = @import("path.zig");
    _ = @import("scanning.zig");
    _ = @import("scanning/scan.zig");
    _ = @import("traversal.zig");
    _ = @import("traversal/plan.zig");
    _ = @import("traversal/Planner.zig");
    _ = @import("yaml.zig");
    _ = @import("yaml/parse.zig");
}
