const std = @import("std");
const Allocator = std.mem.Allocator;
const Environ = std.process.Environ;
const Manifest = @import("../manifest/model.zig").Manifest;
const Index = @import("../manifest/index.zig").Index;
const manifest_testing = @import("../manifest/testing.zig");
const model = @import("model.zig");
const Planner = @import("Planner.zig");

pub const Plan = struct {
    roots: []const Node,
    errors: []const Error,
};

pub const Node = union(enum) {
    directory: struct { dst: []const u8, nodes: []const Node },
    leaf: model.Leaf,
};

pub const Error = union(enum) {
    expansion: @FieldType(model.Error, "expansion"),
    non_root_path_shed_both_absolute: @FieldType(model.Error, "non_root_path_shed_both_absolute"),
    absolute_path_without_shed: @FieldType(model.Error, "absolute_path_without_shed"),
    overlapping_leaves: struct { indexes: []const Index },
    destination_outside_root: @FieldType(model.Error, "destination_outside_root"),
};

pub const DstEntries = struct {
    dst: []const u8,
    entries: []const Planner.Entry,
};

pub fn environ(allocator: Allocator) !Environ.Map {
    var map: Environ.Map = .init(allocator);
    try map.put("HOME", "/home/user");
    return map;
}

pub fn join(allocator: Allocator, base: []const u8, sub_path: []const u8) ![]const u8 {
    return std.fs.path.join(allocator, &.{ base, sub_path });
}

pub fn resolveManifest(allocator: Allocator, name: []const u8, path: []const u8) ![]const Manifest {
    const resolved = try manifest_testing.resolveAndCollect(allocator, &.{.{ .name = name, .path = path }});
    try manifest_testing.expectNoErrors(resolved.events);
    try manifest_testing.expectDoneLast(resolved.events);
    return resolved.manifests;
}

pub fn expectPlan(allocator: Allocator, expected: Plan, actual: model.Plan) !void {
    const errors = try allocator.alloc(Error, actual.errors.len);
    for (actual.errors, errors) |err, *converted| converted.* = switch (err) {
        .overlapping_leaves => |overlap| .{ .overlapping_leaves = .{ .indexes = overlap.indexes.keys() } },
        inline else => |payload, tag| @unionInit(Error, @tagName(tag), payload),
    };
    try std.testing.expectEqualDeep(expected, Plan{ .roots = try convertNodes(allocator, actual.roots), .errors = errors });
}

fn convertNodes(allocator: Allocator, nodes: []const model.Node) Allocator.Error![]const Node {
    const converted = try allocator.alloc(Node, nodes.len);
    for (nodes, converted) |node, *result| result.* = switch (node) {
        .directory => |directory| .{ .directory = .{
            .dst = directory.dst,
            .nodes = try convertNodes(allocator, directory.nodes.items),
        } },
        .leaf => |leaf| .{ .leaf = leaf },
    };
    return converted;
}

pub fn expectEntries(allocator: Allocator, expected: []const DstEntries, actual: Planner.Entries) !void {
    const converted = try allocator.alloc(DstEntries, actual.count());
    for (actual.keys(), actual.values(), converted) |dst, entries, *result| {
        result.* = .{ .dst = dst, .entries = entries.items };
    }
    try std.testing.expectEqualDeep(expected, converted);
}
