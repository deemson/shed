const Scanner = @This();

const std = @import("std");
const Allocator = std.mem.Allocator;
const Io = std.Io;
const traversal = @import("../traversal.zig");
const ManifestIndex = @import("../manifest.zig").Index;
const IndexSegment = @import("../base.zig").IndexSegment;
const order = @import("../path.zig").order;
const Index = @import("index.zig").Index;
const model = @import("model.zig");
const Entry = model.Entry;
const Error = model.Error;
const Event = model.Event;
const Node = model.Node;

arena: Allocator,
gpa: Allocator,
io: Io,
events: *Io.Queue(Event),

pub const ScanError = Allocator.Error || Io.Cancelable;

const Entries = union(enum) {
    entries: []const Entry,
    err: Error,
};

pub fn scan(self: Scanner, roots: []const traversal.Node) ScanError![]const Node {
    const nodes = self.scanNodes(roots) catch |err| switch (err) {
        error.Canceled => |e| return e,
        error.OutOfMemory => |e| {
            try self.putEvent(.done);
            return e;
        },
    };
    try self.putEvent(.done);
    return nodes;
}

fn scanNodes(self: Scanner, traversal_nodes: []const traversal.Node) ScanError![]const Node {
    const slots = try self.gpa.alloc(Allocator.Error!?Node, traversal_nodes.len);
    defer self.gpa.free(slots);

    var group: Io.Group = .init;
    for (traversal_nodes, slots) |traversal_node, *slot| {
        group.async(self.io, scanNodeInto, .{ self, traversal_node, slot });
    }
    try group.await(self.io);

    var nodes: std.ArrayList(Node) = try .initCapacity(self.arena, slots.len);
    for (slots) |slot| if (try slot) |node| nodes.appendAssumeCapacity(node);
    return nodes.items;
}

fn scanNodeInto(self: Scanner, traversal_node: traversal.Node, slot: *Allocator.Error!?Node) Io.Cancelable!void {
    if (self.scanNode(traversal_node)) |node| {
        slot.* = node;
    } else |err| switch (err) {
        error.Canceled => |e| return e,
        error.OutOfMemory => |e| slot.* = e,
    }
}

fn scanNode(self: Scanner, traversal_node: traversal.Node) ScanError!?Node {
    const leaf = switch (traversal_node) {
        .directory => |directory| return .{ .ensure_directory = .{
            .dst = directory.dst,
            .nodes = try self.scanNodes(directory.nodes),
        } },
        .leaf => |leaf| leaf,
    };

    try self.putEvent(.{ .node_scanning_started = .{ .index = leaf.index } });
    const stat = Io.Dir.cwd().statFile(self.io, leaf.src, .{ .follow_symlinks = false }) catch |err| switch (err) {
        error.Canceled => |e| return e,
        else => return self.failNode(leaf.index, .{ .metadata_io = .{ .path = leaf.src, .err = err } }),
    };
    switch (stat.kind) {
        .file => {
            try self.putEvent(.{ .node_scanning_finished = .{ .index = leaf.index, .err = null } });
            return .{ .replace_file = .{ .index = leaf.index, .src = leaf.src, .dst = leaf.dst } };
        },
        .directory => {
            const index: Index = .{ .manifest = leaf.index.manifest, .item = leaf.index.item, .entry = &.{} };
            const entries = switch (try self.scanEntries(index, leaf.src, leaf.dst)) {
                .entries => |entries| entries,
                .err => |err| return self.failNode(leaf.index, err),
            };
            try self.putEvent(.{ .node_scanning_finished = .{ .index = leaf.index, .err = null } });
            return .{ .replace_directory = .{ .index = leaf.index, .src = leaf.src, .dst = leaf.dst, .entries = entries } };
        },
        else => return self.failNode(leaf.index, .{ .unsupported_file_type = .{ .path = leaf.src } }),
    }
}

fn scanEntries(self: Scanner, index: Index, src: []const u8, dst: []const u8) ScanError!Entries {
    const child_srcs = self.readDir(src) catch |err| switch (err) {
        error.OutOfMemory, error.Canceled => |e| return e,
        else => return .{ .err = .{ .read_dir_io = .{ .path = src, .err = err } } },
    };
    defer self.gpa.free(child_srcs);
    std.mem.sort([]const u8, child_srcs, {}, lessThan);

    const slots = try self.gpa.alloc(Allocator.Error!Entry, child_srcs.len);
    defer self.gpa.free(slots);

    var group: Io.Group = .init;
    for (child_srcs, slots, 0..) |child_src, *slot, position| {
        group.async(self.io, scanEntryInto, .{ self, index, position, child_src, dst, slot });
    }
    try group.await(self.io);

    const entries = try self.arena.alloc(Entry, slots.len);
    for (entries, slots) |*entry, slot| entry.* = try slot;
    return .{ .entries = entries };
}

fn readDir(self: Scanner, src: []const u8) (Io.Dir.OpenError || Io.Dir.Iterator.Error || Allocator.Error)![][]const u8 {
    var dir = try Io.Dir.cwd().openDir(self.io, src, .{ .iterate = true });
    defer dir.close(self.io);

    var child_srcs: std.ArrayList([]const u8) = .empty;
    errdefer child_srcs.deinit(self.gpa);
    var iterator = dir.iterate();
    while (try iterator.next(self.io)) |entry| {
        try child_srcs.append(self.gpa, try std.fs.path.join(self.arena, &.{ src, entry.name }));
    }
    return child_srcs.toOwnedSlice(self.gpa);
}

fn lessThan(_: void, a: []const u8, b: []const u8) bool {
    return order(a, b) == .lt;
}

fn scanEntryInto(
    self: Scanner,
    parent_index: Index,
    position: usize,
    src: []const u8,
    parent_dst: []const u8,
    slot: *Allocator.Error!Entry,
) Io.Cancelable!void {
    if (self.startEntry(parent_index, position, src, parent_dst)) |entry| {
        slot.* = entry;
    } else |err| switch (err) {
        error.Canceled => |e| return e,
        error.OutOfMemory => |e| slot.* = e,
    }
}

fn startEntry(self: Scanner, parent_index: Index, position: usize, src: []const u8, parent_dst: []const u8) ScanError!Entry {
    const index: Index = .{
        .manifest = parent_index.manifest,
        .item = parent_index.item,
        .entry = try std.mem.concat(self.arena, IndexSegment, &.{ parent_index.entry, &.{position} }),
    };
    const dst = try std.fs.path.join(self.arena, &.{ parent_dst, std.fs.path.basename(src) });
    return self.scanEntry(index, src, dst);
}

fn scanEntry(self: Scanner, index: Index, src: []const u8, dst: []const u8) ScanError!Entry {
    try self.putEvent(.{ .entry_scanning_started = .{ .index = index } });
    const stat = Io.Dir.cwd().statFile(self.io, src, .{ .follow_symlinks = false }) catch |err| switch (err) {
        error.Canceled => |e| return e,
        else => return self.failEntry(index, src, dst, .{ .metadata_io = .{ .path = src, .err = err } }),
    };
    switch (stat.kind) {
        .directory => {
            const entries = switch (try self.scanEntries(index, src, dst)) {
                .entries => |entries| entries,
                .err => |err| return self.failEntry(index, src, dst, err),
            };
            try self.putEvent(.{ .entry_scanning_finished = .{ .index = index, .err = null } });
            return .{ .directory = .{ .dst = dst, .entries = entries } };
        },
        .file => {
            try self.putEvent(.{ .entry_scanning_finished = .{ .index = index, .err = null } });
            return .{ .file = .{ .src = src, .dst = dst } };
        },
        else => return self.failEntry(index, src, dst, .{ .unsupported_file_type = .{ .path = src } }),
    }
}

fn failNode(self: Scanner, index: ManifestIndex, err: Error) Io.Cancelable!?Node {
    try self.putEvent(.{ .node_scanning_finished = .{ .index = index, .err = err } });
    return null;
}

fn failEntry(self: Scanner, index: Index, src: []const u8, dst: []const u8, err: Error) Io.Cancelable!Entry {
    try self.putEvent(.{ .entry_scanning_finished = .{ .index = index, .err = err } });
    return .{ .unknown = .{ .src = src, .dst = dst } };
}

fn putEvent(self: Scanner, event: Event) Io.Cancelable!void {
    self.events.putOne(self.io, event) catch |err| switch (err) {
        error.Canceled => |e| return e,
        error.Closed => {},
    };
}
