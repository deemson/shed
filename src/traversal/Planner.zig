const Planner = @This();

const std = @import("std");
const Allocator = std.mem.Allocator;
const Environ = std.process.Environ;
const Item = @import("../manifest.zig").Item;
const ItemKind = @import("../manifest.zig").ItemKind;
const Manifest = @import("../manifest.zig").Manifest;
const expandPath = @import("../path.zig").expand;
const startsWith = @import("../path.zig").startsWith;
const model = @import("model.zig");
const Direction = model.Direction;
const Error = model.Error;
const ManifestIndex = @import("../manifest.zig").Index;
const Index = @import("../base.zig").Index;
const IndexSegment = @import("../base.zig").IndexSegment;
const PathField = model.PathField;

arena: Allocator,
gpa: Allocator,
environ: *const Environ.Map,
direction: Direction,
entries: Entries = .empty,
errors: std.ArrayList(Error) = .empty,

pub const Entries = std.array_hash_map.String(std.ArrayList(Entry));

pub const Entry = struct {
    dst_root: ?[]const u8,
    index: ManifestIndex,
    src: []const u8,
};

pub fn deinit(self: *Planner) void {
    for (self.entries.values()) |*list| list.deinit(self.gpa);
    self.entries.deinit(self.gpa);
    self.errors.deinit(self.gpa);
}

pub fn plan(self: *Planner, manifests: []const Manifest) Allocator.Error!void {
    try self.planManifests(&.{}, manifests);
}

fn planManifests(self: *Planner, parent: Index, manifests: []const Manifest) Allocator.Error!void {
    for (manifests, 0..) |manifest, position| {
        try self.planManifest(try self.childIndex(parent, position), manifest);
    }
}

fn planManifest(self: *Planner, index: Index, manifest: Manifest) Allocator.Error!void {
    const directory = std.fs.path.dirname(manifest.location) orelse "";
    const full_index: ManifestIndex = .{ .manifest = index, .item = &.{} };

    const path_value = if (manifest.path) |path| (try self.expand(full_index, .path, path)) orelse return else null;
    defer if (path_value) |value| self.gpa.free(value);
    const path = try std.fs.path.resolveAlloc(self.arena, &.{path_value orelse ""});

    const shed_value = if (manifest.shed) |shed| (try self.expand(full_index, .shed, shed)) orelse return else null;
    defer if (shed_value) |value| self.gpa.free(value);
    const shed = try std.fs.path.resolveAlloc(self.arena, &.{ directory, shed_value orelse "" });

    try self.planManifests(index, manifest.manifests);

    const dst_root = if (manifest.path != null or manifest.shed != null) self.direction.dst(path, shed) else null;

    try self.planItemKinds(full_index, path, shed, dst_root, manifest.items);
}

fn planItemKinds(
    self: *Planner,
    parent: ManifestIndex,
    path_parent: []const u8,
    shed_parent: []const u8,
    dst_root: ?[]const u8,
    item_kinds: []const ItemKind,
) Allocator.Error!void {
    for (item_kinds, 0..) |item_kind, position| {
        const index: ManifestIndex = .{ .manifest = parent.manifest, .item = try self.childIndex(parent.item, position) };
        switch (item_kind) {
            .item => |item| try self.planItem(index, path_parent, shed_parent, dst_root, item),
            .path => |path| try self.planItem(index, path_parent, shed_parent, dst_root, .{ .path = path }),
        }
    }
}

fn planItem(
    self: *Planner,
    index: ManifestIndex,
    path_parent: []const u8,
    shed_parent: []const u8,
    dst_root: ?[]const u8,
    item: Item,
) Allocator.Error!void {
    const item_path = (try self.expand(index, .path, item.path)) orelse return;
    defer self.gpa.free(item_path);
    const item_shed = if (item.shed) |shed| (try self.expand(index, .shed, shed)) orelse return else null;
    defer if (item_shed) |shed| self.gpa.free(shed);

    const path_is_absolute = std.fs.path.isAbsolute(item_path);
    const shed_is_absolute = if (item_shed) |shed| std.fs.path.isAbsolute(shed) else false;

    if (path_is_absolute and item_shed == null) {
        try self.errors.append(self.gpa, .{ .absolute_path_without_shed = .{ .index = index } });
        return;
    }

    if (index.item.len > 1 and path_is_absolute and shed_is_absolute) {
        try self.errors.append(self.gpa, .{ .non_root_path_shed_both_absolute = .{ .index = index } });
        return;
    }

    const path = try std.fs.path.resolveAlloc(self.arena, &.{ path_parent, item_path });
    const shed = try std.fs.path.resolveAlloc(self.arena, &.{ shed_parent, item_shed orelse item_path });

    if (item.items) |children| {
        const child_dst_root = dst_root orelse self.direction.dst(path, shed);
        try self.planItemKinds(index, path, shed, child_dst_root, children);
        return;
    }

    const src = self.direction.src(path, shed);
    const dst = self.direction.dst(path, shed);

    if (dst_root) |root| {
        if (!startsWith(dst, root)) {
            try self.errors.append(self.gpa, .{ .destination_outside_root = .{ .index = index, .root = root, .dst = dst } });
            return;
        }
    }

    const result = try self.entries.getOrPut(self.gpa, dst);
    if (!result.found_existing) result.value_ptr.* = .empty;
    try result.value_ptr.append(self.gpa, .{ .dst_root = dst_root, .index = index, .src = src });
}

fn expand(self: *Planner, index: ManifestIndex, field: PathField, value: []const u8) Allocator.Error!?[]const u8 {
    var variable: []const u8 = undefined;
    return expandPath(self.gpa, self.environ, value, &variable) catch |err| switch (err) {
        error.OutOfMemory => |e| return e,
        error.UnsetVariable => {
            try self.errors.append(self.gpa, .{ .expansion = .{ .index = index, .field = field, .variable = variable } });
            return null;
        },
    };
}

fn childIndex(self: *Planner, parent: Index, position: usize) Allocator.Error!Index {
    const index = try self.arena.alloc(IndexSegment, parent.len + 1);
    @memcpy(index[0..parent.len], parent);
    index[parent.len] = position;
    return index;
}

const testing = @import("testing.zig");

test "preserves a declared manifest destination root" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const allocator = arena.allocator();
    var environ = try testing.environ(allocator);

    const manifest: Manifest = .{
        .name = "manifest",
        .location = "/shed/manifest.yaml",
        .path = "/config",
        .items = &.{ .{ .path = "a" }, .{ .path = "b" } },
    };

    var planner: Planner = .{ .arena = allocator, .gpa = std.testing.allocator, .environ = &environ, .direction = .get };
    defer planner.deinit();
    try planner.plan(&.{manifest});

    try std.testing.expectEqual(0, planner.errors.items.len);
    try testing.expectEntries(allocator, &.{
        .{ .dst = "/config/a", .entries = &.{.{ .dst_root = "/config", .index = .{ .manifest = &.{0}, .item = &.{0} }, .src = "/shed/a" }} },
        .{ .dst = "/config/b", .entries = &.{.{ .dst_root = "/config", .index = .{ .manifest = &.{0}, .item = &.{1} }, .src = "/shed/b" }} },
    }, planner.entries);
}

test "does not infer a destination root from a common ancestor" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const allocator = arena.allocator();
    var environ = try testing.environ(allocator);

    const manifest: Manifest = .{
        .name = "manifest",
        .location = "/shed/manifest.yaml",
        .items = &.{
            .{ .item = .{ .path = "/config/a", .shed = "a" } },
            .{ .item = .{ .path = "/config/b", .shed = "b" } },
        },
    };

    var planner: Planner = .{ .arena = allocator, .gpa = std.testing.allocator, .environ = &environ, .direction = .get };
    defer planner.deinit();
    try planner.plan(&.{manifest});

    try std.testing.expectEqual(0, planner.errors.items.len);
    try testing.expectEntries(allocator, &.{
        .{ .dst = "/config/a", .entries = &.{.{ .dst_root = null, .index = .{ .manifest = &.{0}, .item = &.{0} }, .src = "/shed/a" }} },
        .{ .dst = "/config/b", .entries = &.{.{ .dst_root = null, .index = .{ .manifest = &.{0}, .item = &.{1} }, .src = "/shed/b" }} },
    }, planner.entries);
}

test "expands manifest root and normalizes joined item paths" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const allocator = arena.allocator();
    var environ = try testing.environ(allocator);

    const manifest: Manifest = .{
        .name = "manifest",
        .location = "/dotfiles/shed/manifest.yaml",
        .path = "$HOME/.config/app",
        .shed = "../app",
        .items = &.{
            .{ .item = .{ .path = "config" } },
            .{ .item = .{ .path = "dir/../schema" } },
        },
    };

    var planner: Planner = .{ .arena = allocator, .gpa = std.testing.allocator, .environ = &environ, .direction = .get };
    defer planner.deinit();
    try planner.plan(&.{manifest});

    try std.testing.expectEqual(0, planner.errors.items.len);
    try testing.expectEntries(allocator, &.{
        .{ .dst = "/home/user/.config/app/config", .entries = &.{.{ .dst_root = "/home/user/.config/app", .index = .{ .manifest = &.{0}, .item = &.{0} }, .src = "/dotfiles/app/config" }} },
        .{ .dst = "/home/user/.config/app/schema", .entries = &.{.{ .dst_root = "/home/user/.config/app", .index = .{ .manifest = &.{0}, .item = &.{1} }, .src = "/dotfiles/app/schema" }} },
    }, planner.entries);
}

test "expands the item path on the shed side without a shed" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const allocator = arena.allocator();
    var environ = try testing.environ(allocator);

    const manifest: Manifest = .{
        .name = "manifest",
        .location = "/shed/manifest.yaml",
        .path = "/config",
        .items = &.{ .{ .path = "prefix-${HOME}" }, .{ .path = "plain" } },
    };

    for ([_]Direction{ .put, .get }) |direction| {
        var planner: Planner = .{ .arena = allocator, .gpa = std.testing.allocator, .environ = &environ, .direction = direction };
        defer planner.deinit();
        try planner.plan(&.{manifest});

        const dst_root = direction.dst("/config", "/shed");
        const expanded_path = "/config/prefix-/home/user";
        const expanded_shed = "/shed/prefix-/home/user";

        try std.testing.expectEqual(0, planner.errors.items.len);
        try testing.expectEntries(allocator, &.{
            .{ .dst = direction.dst(expanded_path, expanded_shed), .entries = &.{.{ .dst_root = dst_root, .index = .{ .manifest = &.{0}, .item = &.{0} }, .src = direction.src(expanded_path, expanded_shed) }} },
            .{ .dst = direction.dst("/config/plain", "/shed/plain"), .entries = &.{.{ .dst_root = dst_root, .index = .{ .manifest = &.{0}, .item = &.{1} }, .src = direction.src("/config/plain", "/shed/plain") }} },
        }, planner.entries);
    }
}
