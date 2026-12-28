const std = @import("std");
const Allocator = std.mem.Allocator;
const Environ = std.process.Environ;
const Manifest = @import("../manifest/model.zig").Manifest;
const order = @import("../path.zig").order;
const startsWith = @import("../path.zig").startsWith;
const model = @import("model.zig");
const Direction = model.Direction;
const Error = model.Error;
const IndexSet = @import("../manifest/index.zig").IndexSet;
const Leaf = model.Leaf;
const Node = model.Node;
const Plan = model.Plan;
const Planner = @import("Planner.zig");
const Entry = Planner.Entry;

pub fn plan(
    arena: Allocator,
    gpa: Allocator,
    environ: *const Environ.Map,
    direction: Direction,
    manifests: []const Manifest,
) Allocator.Error!Plan {
    var planner: Planner = .{ .arena = arena, .gpa = gpa, .environ = environ, .direction = direction };
    defer planner.deinit();
    try planner.plan(manifests);
    planner.entries.sort(SortContext{ .dsts = planner.entries.keys() });

    const leaves = try collectNonOverlappingEntries(arena, gpa, &planner.entries, &planner.errors);
    defer gpa.free(leaves);
    try normalizeDstRoots(gpa, leaves);

    var roots = try buildRoots(gpa, leaves);
    defer freeNodes(gpa, &roots);

    return .{
        .roots = try copyNodes(arena, roots.items),
        .errors = try arena.dupe(Error, planner.errors.items),
    };
}

const SortContext = struct {
    dsts: []const []const u8,

    pub fn lessThan(self: SortContext, a: usize, b: usize) bool {
        return order(self.dsts[a], self.dsts[b]) == .lt;
    }
};

const DstEntry = struct {
    dst: []const u8,
    entry: Entry,
};

fn collectNonOverlappingEntries(
    arena: Allocator,
    gpa: Allocator,
    entries: *const Planner.Entries,
    errors: *std.ArrayList(Error),
) Allocator.Error![]DstEntry {
    const dsts = entries.keys();
    const lists = entries.values();
    const omitted = try gpa.alloc(bool, dsts.len);
    defer gpa.free(omitted);
    @memset(omitted, false);
    var valid: std.ArrayList(DstEntry) = .empty;
    errdefer valid.deinit(gpa);

    for (dsts, lists, 0..) |dst, entries_at_dst, position| {
        if (omitted[position]) continue;

        var indexes: IndexSet = .empty;
        for (entries_at_dst.items) |entry| try indexes.put(arena, entry.index, {});

        for (dsts[position + 1 ..], lists[position + 1 ..], position + 1..) |descendant_dst, descendant_entries, descendant| {
            if (!startsWith(descendant_dst, dst)) continue;
            omitted[descendant] = true;
            for (descendant_entries.items) |entry| try indexes.put(arena, entry.index, {});
        }

        if (indexes.count() > 1) {
            try errors.append(gpa, .{ .overlapping_leaves = .{ .indexes = indexes } });
        } else {
            try valid.append(gpa, .{ .dst = dst, .entry = entries_at_dst.items[0] });
        }
    }

    return valid.toOwnedSlice(gpa);
}

fn normalizeDstRoots(gpa: Allocator, dst_entries: []DstEntry) Allocator.Error!void {
    var declared_roots: std.ArrayList([]const u8) = .empty;
    defer declared_roots.deinit(gpa);
    for (dst_entries) |dst_entry| {
        if (dst_entry.entry.dst_root) |root| try declared_roots.append(gpa, root);
    }

    for (dst_entries) |*dst_entry| {
        const root = dst_entry.entry.dst_root orelse continue;
        var normalized = root;
        for (declared_roots.items) |candidate| {
            if (startsWith(root, candidate) and candidate.len < normalized.len) normalized = candidate;
        }
        dst_entry.entry.dst_root = normalized;
    }
}

const WipNode = union(enum) {
    directory: struct { dst: []const u8, nodes: std.ArrayList(WipNode) },
    leaf: Leaf,
};

fn buildRoots(gpa: Allocator, dst_entries: []const DstEntry) Allocator.Error!std.ArrayList(WipNode) {
    var roots: std.ArrayList(WipNode) = .empty;
    errdefer freeNodes(gpa, &roots);

    for (dst_entries) |dst_entry| {
        const leaf: WipNode = .{ .leaf = .{ .index = dst_entry.entry.index, .src = dst_entry.entry.src, .dst = dst_entry.dst } };

        const dst_root = dst_entry.entry.dst_root orelse {
            try roots.append(gpa, leaf);
            continue;
        };

        const nodes = for (roots.items) |*root| {
            switch (root.*) {
                .directory => |*directory| if (std.mem.eql(u8, directory.dst, dst_root)) break &directory.nodes,
                .leaf => {},
            }
        } else blk: {
            try roots.append(gpa, .{ .directory = .{ .dst = dst_root, .nodes = .empty } });
            break :blk &roots.items[roots.items.len - 1].directory.nodes;
        };

        try insertLeaf(gpa, nodes, dst_root, leaf);
    }

    return roots;
}

fn insertLeaf(gpa: Allocator, nodes: *std.ArrayList(WipNode), root: []const u8, leaf: WipNode) Allocator.Error!void {
    var children = nodes;
    var components = std.fs.path.componentIterator(leaf.leaf.dst);

    while (components.next()) |component| {
        if (components.peekNext() == null) break;
        if (component.path.len <= root.len) continue;

        const position = for (children.items, 0..) |node, position| {
            switch (node) {
                .directory => |directory| if (std.mem.eql(u8, directory.dst, component.path)) break position,
                .leaf => {},
            }
        } else blk: {
            const position = for (children.items, 0..) |node, position| {
                if (node == .leaf) break position;
            } else children.items.len;
            try children.insert(gpa, position, .{ .directory = .{ .dst = component.path, .nodes = .empty } });
            break :blk position;
        };
        children = &children.items[position].directory.nodes;
    }

    try children.append(gpa, leaf);
}

fn copyNodes(arena: Allocator, nodes: []const WipNode) Allocator.Error![]const Node {
    const copied = try arena.alloc(Node, nodes.len);
    for (nodes, copied) |node, *result| result.* = switch (node) {
        .directory => |directory| .{ .directory = .{
            .dst = directory.dst,
            .nodes = try copyNodes(arena, directory.nodes.items),
        } },
        .leaf => |leaf| .{ .leaf = leaf },
    };
    return copied;
}

fn freeNodes(gpa: Allocator, nodes: *std.ArrayList(WipNode)) void {
    for (nodes.items) |*node| switch (node.*) {
        .directory => |*directory| freeNodes(gpa, &directory.nodes),
        .leaf => {},
    };
    nodes.deinit(gpa);
}

const manifest_testing = @import("../manifest/testing.zig");
const testing = @import("testing.zig");

test "groups siblings with full destinations and directories before leaves" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const allocator = arena.allocator();
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const root = try tmp.dir.realPathFileAlloc(std.testing.io, ".", allocator);
    const path_dir = try testing.join(allocator, root, "path");

    const manifest_path = try manifest_testing.writeManifest(allocator, tmp.dir, "shed/manifest", try std.fmt.allocPrint(allocator,
        \\path: {s}
        \\items:
        \\  - a
        \\  - z/b
        \\  - z/c
        \\
    , .{path_dir}));
    const manifest_directory = std.fs.path.dirname(manifest_path).?;
    const manifests = try testing.resolveManifest(allocator, "manifest", manifest_path);
    var environ = try testing.environ(allocator);

    const actual = try plan(allocator, std.testing.allocator, &environ, .get, manifests);

    try testing.expectPlan(allocator, .{
        .roots = &.{.{ .directory = .{ .dst = path_dir, .nodes = &.{
            .{ .directory = .{ .dst = try testing.join(allocator, path_dir, "z"), .nodes = &.{
                .{ .leaf = .{ .index = .{ .manifest = &.{0}, .item = &.{1} }, .src = try testing.join(allocator, manifest_directory, "z/b"), .dst = try testing.join(allocator, path_dir, "z/b") } },
                .{ .leaf = .{ .index = .{ .manifest = &.{0}, .item = &.{2} }, .src = try testing.join(allocator, manifest_directory, "z/c"), .dst = try testing.join(allocator, path_dir, "z/c") } },
            } } },
            .{ .leaf = .{ .index = .{ .manifest = &.{0}, .item = &.{0} }, .src = try testing.join(allocator, manifest_directory, "a"), .dst = try testing.join(allocator, path_dir, "a") } },
        } } }},
        .errors = &.{},
    }, actual);
}

test "plans two root leaves for get" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const allocator = arena.allocator();
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const root = try tmp.dir.realPathFileAlloc(std.testing.io, ".", allocator);
    const path_dir = try testing.join(allocator, root, "path");

    const manifest_path = try manifest_testing.writeManifest(allocator, tmp.dir, "shed/manifest", try std.fmt.allocPrint(allocator,
        \\items:
        \\  - path: {s}/leaf1
        \\    shed: leaf1
        \\  - path: {s}/leaf2
        \\    shed: leaf2
        \\
    , .{ path_dir, path_dir }));
    const manifest_directory = std.fs.path.dirname(manifest_path).?;
    const manifests = try testing.resolveManifest(allocator, "manifest", manifest_path);
    var environ = try testing.environ(allocator);

    const actual = try plan(allocator, std.testing.allocator, &environ, .get, manifests);

    try testing.expectPlan(allocator, .{
        .roots = &.{
            .{ .leaf = .{ .index = .{ .manifest = &.{0}, .item = &.{0} }, .src = try testing.join(allocator, manifest_directory, "leaf1"), .dst = try testing.join(allocator, path_dir, "leaf1") } },
            .{ .leaf = .{ .index = .{ .manifest = &.{0}, .item = &.{1} }, .src = try testing.join(allocator, manifest_directory, "leaf2"), .dst = try testing.join(allocator, path_dir, "leaf2") } },
        },
        .errors = &.{},
    }, actual);
}

test "plans bare leaves under a manifest level path for put" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const allocator = arena.allocator();
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const root = try tmp.dir.realPathFileAlloc(std.testing.io, ".", allocator);
    const path_dir = try testing.join(allocator, root, "path");

    const manifest_path = try manifest_testing.writeManifest(allocator, tmp.dir, "shed/manifest", try std.fmt.allocPrint(allocator,
        \\path: {s}
        \\items:
        \\  - leaf1
        \\  - leaf2
        \\
    , .{path_dir}));
    const manifest_directory = std.fs.path.dirname(manifest_path).?;
    const manifests = try testing.resolveManifest(allocator, "manifest", manifest_path);
    var environ = try testing.environ(allocator);

    const actual = try plan(allocator, std.testing.allocator, &environ, .put, manifests);

    try testing.expectPlan(allocator, .{
        .roots = &.{.{ .directory = .{ .dst = manifest_directory, .nodes = &.{
            .{ .leaf = .{ .index = .{ .manifest = &.{0}, .item = &.{0} }, .src = try testing.join(allocator, path_dir, "leaf1"), .dst = try testing.join(allocator, manifest_directory, "leaf1") } },
            .{ .leaf = .{ .index = .{ .manifest = &.{0}, .item = &.{1} }, .src = try testing.join(allocator, path_dir, "leaf2"), .dst = try testing.join(allocator, manifest_directory, "leaf2") } },
        } } }},
        .errors = &.{},
    }, actual);
}

test "plans nested explicit leaves for get" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const allocator = arena.allocator();
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const root = try tmp.dir.realPathFileAlloc(std.testing.io, ".", allocator);
    const path_dir = try testing.join(allocator, root, "path");

    const manifest_path = try manifest_testing.writeManifest(allocator, tmp.dir, "shed/manifest", try std.fmt.allocPrint(allocator,
        \\items:
        \\  - path: {s}
        \\    shed: .
        \\    items:
        \\      - path: dir1
        \\        items:
        \\          - path: dir2
        \\            items:
        \\              - leaf1
        \\              - leaf2
        \\
    , .{path_dir}));
    const manifest_directory = std.fs.path.dirname(manifest_path).?;
    const manifests = try testing.resolveManifest(allocator, "manifest", manifest_path);
    var environ = try testing.environ(allocator);

    const actual = try plan(allocator, std.testing.allocator, &environ, .get, manifests);

    try testing.expectPlan(allocator, .{
        .roots = &.{.{ .directory = .{ .dst = path_dir, .nodes = &.{
            .{ .directory = .{ .dst = try testing.join(allocator, path_dir, "dir1"), .nodes = &.{
                .{ .directory = .{ .dst = try testing.join(allocator, path_dir, "dir1/dir2"), .nodes = &.{
                    .{ .leaf = .{ .index = .{ .manifest = &.{0}, .item = &.{ 0, 0, 0, 0 } }, .src = try testing.join(allocator, manifest_directory, "dir1/dir2/leaf1"), .dst = try testing.join(allocator, path_dir, "dir1/dir2/leaf1") } },
                    .{ .leaf = .{ .index = .{ .manifest = &.{0}, .item = &.{ 0, 0, 0, 1 } }, .src = try testing.join(allocator, manifest_directory, "dir1/dir2/leaf2"), .dst = try testing.join(allocator, path_dir, "dir1/dir2/leaf2") } },
                } } },
            } } },
        } } }},
        .errors = &.{},
    }, actual);
}

test "plans bare leaves under a manifest level path for get" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const allocator = arena.allocator();
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const root = try tmp.dir.realPathFileAlloc(std.testing.io, ".", allocator);
    const path_dir = try testing.join(allocator, root, "path");

    const manifest_path = try manifest_testing.writeManifest(allocator, tmp.dir, "shed/manifest", try std.fmt.allocPrint(allocator,
        \\path: {s}
        \\items:
        \\  - leaf1
        \\  - leaf2
        \\
    , .{path_dir}));
    const manifest_directory = std.fs.path.dirname(manifest_path).?;
    const manifests = try testing.resolveManifest(allocator, "manifest", manifest_path);
    var environ = try testing.environ(allocator);

    const actual = try plan(allocator, std.testing.allocator, &environ, .get, manifests);

    try testing.expectPlan(allocator, .{
        .roots = &.{.{ .directory = .{ .dst = path_dir, .nodes = &.{
            .{ .leaf = .{ .index = .{ .manifest = &.{0}, .item = &.{0} }, .src = try testing.join(allocator, manifest_directory, "leaf1"), .dst = try testing.join(allocator, path_dir, "leaf1") } },
            .{ .leaf = .{ .index = .{ .manifest = &.{0}, .item = &.{1} }, .src = try testing.join(allocator, manifest_directory, "leaf2"), .dst = try testing.join(allocator, path_dir, "leaf2") } },
        } } }},
        .errors = &.{},
    }, actual);
}

test "plans overlapping manifest paths with traversal dependencies for get" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const allocator = arena.allocator();
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const root = try tmp.dir.realPathFileAlloc(std.testing.io, ".", allocator);
    const path_dir = try testing.join(allocator, root, "path");

    const main_manifest_path = try manifest_testing.writeManifest(allocator, tmp.dir, "shed/main-manifest",
        \\include:
        \\  - manifest1
        \\  - manifest2
        \\
    );
    _ = try manifest_testing.writeManifest(allocator, tmp.dir, "shed/manifest1", try std.fmt.allocPrint(allocator,
        \\path: {s}/sub-dir1/sub-dir2
        \\items:
        \\  - sub-dir-leaf
        \\
    , .{path_dir}));
    _ = try manifest_testing.writeManifest(allocator, tmp.dir, "shed/manifest2", try std.fmt.allocPrint(allocator,
        \\path: {s}
        \\items:
        \\  - top-leaf
        \\
    , .{path_dir}));
    const manifest_directory = std.fs.path.dirname(main_manifest_path).?;
    const manifests = try testing.resolveManifest(allocator, "manifest", main_manifest_path);
    var environ = try testing.environ(allocator);

    const actual = try plan(allocator, std.testing.allocator, &environ, .get, manifests);

    try testing.expectPlan(allocator, .{
        .roots = &.{.{ .directory = .{ .dst = path_dir, .nodes = &.{
            .{ .directory = .{ .dst = try testing.join(allocator, path_dir, "sub-dir1"), .nodes = &.{
                .{ .directory = .{ .dst = try testing.join(allocator, path_dir, "sub-dir1/sub-dir2"), .nodes = &.{
                    .{ .leaf = .{ .index = .{ .manifest = &.{ 0, 0 }, .item = &.{0} }, .src = try testing.join(allocator, manifest_directory, "sub-dir-leaf"), .dst = try testing.join(allocator, path_dir, "sub-dir1/sub-dir2/sub-dir-leaf") } },
                } } },
            } } },
            .{ .leaf = .{ .index = .{ .manifest = &.{ 0, 1 }, .item = &.{0} }, .src = try testing.join(allocator, manifest_directory, "top-leaf"), .dst = try testing.join(allocator, path_dir, "top-leaf") } },
        } } }},
        .errors = &.{},
    }, actual);
}

test "does not merge manifest paths that only share a common ancestor for get" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const allocator = arena.allocator();
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const root = try tmp.dir.realPathFileAlloc(std.testing.io, ".", allocator);
    const path_dir = try testing.join(allocator, root, "path");

    const main_manifest_path = try manifest_testing.writeManifest(allocator, tmp.dir, "shed/main-manifest",
        \\include:
        \\  - manifest1
        \\  - manifest2
        \\
    );
    _ = try manifest_testing.writeManifest(allocator, tmp.dir, "shed/manifest1", try std.fmt.allocPrint(allocator,
        \\path: {s}/sub-dir1
        \\items:
        \\  - sub-dir1-leaf
        \\
    , .{path_dir}));
    _ = try manifest_testing.writeManifest(allocator, tmp.dir, "shed/manifest2", try std.fmt.allocPrint(allocator,
        \\path: {s}/sub-dir2
        \\items:
        \\  - sub-dir2-leaf
        \\
    , .{path_dir}));
    const manifest_directory = std.fs.path.dirname(main_manifest_path).?;
    const manifests = try testing.resolveManifest(allocator, "main-manifest", main_manifest_path);
    var environ = try testing.environ(allocator);

    const actual = try plan(allocator, std.testing.allocator, &environ, .get, manifests);

    try testing.expectPlan(allocator, .{
        .roots = &.{
            .{ .directory = .{ .dst = try testing.join(allocator, path_dir, "sub-dir1"), .nodes = &.{
                .{ .leaf = .{ .index = .{ .manifest = &.{ 0, 0 }, .item = &.{0} }, .src = try testing.join(allocator, manifest_directory, "sub-dir1-leaf"), .dst = try testing.join(allocator, path_dir, "sub-dir1/sub-dir1-leaf") } },
            } } },
            .{ .directory = .{ .dst = try testing.join(allocator, path_dir, "sub-dir2"), .nodes = &.{
                .{ .leaf = .{ .index = .{ .manifest = &.{ 0, 1 }, .item = &.{0} }, .src = try testing.join(allocator, manifest_directory, "sub-dir2-leaf"), .dst = try testing.join(allocator, path_dir, "sub-dir2/sub-dir2-leaf") } },
            } } },
        },
        .errors = &.{},
    }, actual);
}

test "omits overlapping leaves and plans unrelated leaves for get" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const allocator = arena.allocator();
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const root = try tmp.dir.realPathFileAlloc(std.testing.io, ".", allocator);
    const path_dir = try testing.join(allocator, root, "path");

    const manifest_path = try manifest_testing.writeManifest(allocator, tmp.dir, "shed/manifest", try std.fmt.allocPrint(allocator,
        \\items:
        \\  - path: {s}/valid-leaf
        \\    shed: valid-leaf
        \\  - path: {s}/leaf
        \\    shed: leaf1
        \\  - path: {s}/leaf
        \\    shed: leaf2
        \\
    , .{ path_dir, path_dir, path_dir }));
    const manifest_directory = std.fs.path.dirname(manifest_path).?;
    const manifests = try testing.resolveManifest(allocator, "manifest", manifest_path);
    var environ = try testing.environ(allocator);

    const actual = try plan(allocator, std.testing.allocator, &environ, .get, manifests);

    try testing.expectPlan(allocator, .{
        .roots = &.{
            .{ .leaf = .{ .index = .{ .manifest = &.{0}, .item = &.{0} }, .src = try testing.join(allocator, manifest_directory, "valid-leaf"), .dst = try testing.join(allocator, path_dir, "valid-leaf") } },
        },
        .errors = &.{.{ .overlapping_leaves = .{ .indexes = &.{
            .{ .manifest = &.{0}, .item = &.{1} },
            .{ .manifest = &.{0}, .item = &.{2} },
        } } }},
    }, actual);
}

test "omits ancestor and descendant leaves and plans unrelated leaves for get" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const allocator = arena.allocator();
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const root = try tmp.dir.realPathFileAlloc(std.testing.io, ".", allocator);
    const path_dir = try testing.join(allocator, root, "path");

    const manifest_path = try manifest_testing.writeManifest(allocator, tmp.dir, "shed/manifest", try std.fmt.allocPrint(allocator,
        \\items:
        \\  - path: {s}/valid-leaf
        \\    shed: valid-leaf
        \\  - path: {s}/overlap
        \\    shed: ancestor-leaf
        \\  - path: {s}/overlap/descendant
        \\    shed: descendant-leaf
        \\
    , .{ path_dir, path_dir, path_dir }));
    const manifest_directory = std.fs.path.dirname(manifest_path).?;
    const manifests = try testing.resolveManifest(allocator, "manifest", manifest_path);
    var environ = try testing.environ(allocator);

    const actual = try plan(allocator, std.testing.allocator, &environ, .get, manifests);

    try testing.expectPlan(allocator, .{
        .roots = &.{
            .{ .leaf = .{ .index = .{ .manifest = &.{0}, .item = &.{0} }, .src = try testing.join(allocator, manifest_directory, "valid-leaf"), .dst = try testing.join(allocator, path_dir, "valid-leaf") } },
        },
        .errors = &.{.{ .overlapping_leaves = .{ .indexes = &.{
            .{ .manifest = &.{0}, .item = &.{1} },
            .{ .manifest = &.{0}, .item = &.{2} },
        } } }},
    }, actual);
}

test "omits non root items with absolute path and shed and plans unrelated items for get" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const allocator = arena.allocator();
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const root = try tmp.dir.realPathFileAlloc(std.testing.io, ".", allocator);
    const path_dir = try testing.join(allocator, root, "path");
    const shed_dir = try testing.join(allocator, root, "shed");

    const manifest_path = try manifest_testing.writeManifest(allocator, tmp.dir, "shed/manifest", try std.fmt.allocPrint(allocator,
        \\items:
        \\  - path: {s}
        \\    shed: .
        \\    items:
        \\      - valid-leaf
        \\      - path: {s}/invalid-leaf
        \\        shed: {s}/invalid-leaf
        \\
    , .{ path_dir, path_dir, shed_dir }));
    const manifest_directory = std.fs.path.dirname(manifest_path).?;
    const manifests = try testing.resolveManifest(allocator, "manifest", manifest_path);
    var environ = try testing.environ(allocator);

    const actual = try plan(allocator, std.testing.allocator, &environ, .get, manifests);

    try testing.expectPlan(allocator, .{
        .roots = &.{.{ .directory = .{ .dst = path_dir, .nodes = &.{
            .{ .leaf = .{ .index = .{ .manifest = &.{0}, .item = &.{ 0, 0 } }, .src = try testing.join(allocator, manifest_directory, "valid-leaf"), .dst = try testing.join(allocator, path_dir, "valid-leaf") } },
        } } }},
        .errors = &.{.{ .non_root_path_shed_both_absolute = .{ .index = .{ .manifest = &.{0}, .item = &.{ 0, 1 } } } }},
    }, actual);
}

test "plans normalized manifest shed and item paths for put" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const allocator = arena.allocator();
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    const manifest_path = try manifest_testing.writeManifest(allocator, tmp.dir, "shed/manifest",
        \\path: $HOME/.config/app
        \\shed: ../app
        \\items:
        \\  - config
        \\  - dir/../schema
        \\
    );
    const manifest_directory = std.fs.path.dirname(manifest_path).?;
    const app_dir = try testing.join(allocator, std.fs.path.dirname(manifest_directory).?, "app");
    const manifests = try testing.resolveManifest(allocator, "manifest", manifest_path);
    var environ = try testing.environ(allocator);

    const actual = try plan(allocator, std.testing.allocator, &environ, .put, manifests);

    try testing.expectPlan(allocator, .{
        .roots = &.{.{ .directory = .{ .dst = app_dir, .nodes = &.{
            .{ .leaf = .{ .index = .{ .manifest = &.{0}, .item = &.{0} }, .src = "/home/user/.config/app/config", .dst = try testing.join(allocator, app_dir, "config") } },
            .{ .leaf = .{ .index = .{ .manifest = &.{0}, .item = &.{1} }, .src = "/home/user/.config/app/schema", .dst = try testing.join(allocator, app_dir, "schema") } },
        } } }},
        .errors = &.{},
    }, actual);
}

test "omits leaves escaping the manifest destination root and plans valid siblings for get" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const allocator = arena.allocator();
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    const manifest_path = try manifest_testing.writeManifest(allocator, tmp.dir, "shed/manifest",
        \\path: $HOME/.config/app
        \\shed: ../app
        \\items:
        \\  - ../escaping-leaf
        \\  - normal leaf
        \\
    );
    const manifest_directory = std.fs.path.dirname(manifest_path).?;
    const app_dir = try testing.join(allocator, std.fs.path.dirname(manifest_directory).?, "app");
    const manifests = try testing.resolveManifest(allocator, "manifest", manifest_path);
    var environ = try testing.environ(allocator);

    const actual = try plan(allocator, std.testing.allocator, &environ, .get, manifests);

    try testing.expectPlan(allocator, .{
        .roots = &.{.{ .directory = .{ .dst = "/home/user/.config/app", .nodes = &.{
            .{ .leaf = .{ .index = .{ .manifest = &.{0}, .item = &.{1} }, .src = try testing.join(allocator, app_dir, "normal leaf"), .dst = "/home/user/.config/app/normal leaf" } },
        } } }},
        .errors = &.{.{ .destination_outside_root = .{
            .index = .{ .manifest = &.{0}, .item = &.{0} },
            .root = "/home/user/.config/app",
            .dst = "/home/user/.config/escaping-leaf",
        } }},
    }, actual);
}

test "omits items with absolute path and no shed and plans unrelated items for put" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const allocator = arena.allocator();
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const root = try tmp.dir.realPathFileAlloc(std.testing.io, ".", allocator);
    const path_dir = try testing.join(allocator, root, "path");

    const manifest_path = try manifest_testing.writeManifest(allocator, tmp.dir, "shed/manifest", try std.fmt.allocPrint(allocator,
        \\items:
        \\  - {s}/invalid-leaf
        \\  - path: {s}/invalid-parent
        \\    items:
        \\      - child
        \\  - path: {s}/valid-leaf
        \\    shed: valid-leaf
        \\
    , .{ path_dir, path_dir, path_dir }));
    const manifest_directory = std.fs.path.dirname(manifest_path).?;
    const manifests = try testing.resolveManifest(allocator, "manifest", manifest_path);
    var environ = try testing.environ(allocator);

    const actual = try plan(allocator, std.testing.allocator, &environ, .put, manifests);

    try testing.expectPlan(allocator, .{
        .roots = &.{
            .{ .leaf = .{ .index = .{ .manifest = &.{0}, .item = &.{2} }, .src = try testing.join(allocator, path_dir, "valid-leaf"), .dst = try testing.join(allocator, manifest_directory, "valid-leaf") } },
        },
        .errors = &.{
            .{ .absolute_path_without_shed = .{ .index = .{ .manifest = &.{0}, .item = &.{0} } } },
            .{ .absolute_path_without_shed = .{ .index = .{ .manifest = &.{0}, .item = &.{1} } } },
        },
    }, actual);
}
