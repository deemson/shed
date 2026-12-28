const std = @import("std");
const Allocator = std.mem.Allocator;
const Io = std.Io;
const traversal = @import("../traversal.zig");
const model = @import("model.zig");
const Entry = model.Entry;
const Event = model.Event;
const Node = model.Node;
const scan = @import("scan.zig").scan;

pub const Scanned = struct {
    nodes: []const Node,
    events: []const Event,
};

pub fn scanAndCollect(allocator: Allocator, roots: []const traversal.Node) !Scanned {
    const io = std.testing.io;
    var buffer: [1]Event = undefined;
    var queue: Io.Queue(Event) = .init(&buffer);

    var future = try io.concurrent(scan, .{ allocator, std.testing.allocator, io, &queue, roots });

    var events: std.ArrayList(Event) = .empty;
    while (true) {
        const event = try queue.getOne(io);
        try events.append(allocator, event);
        if (event == .done) break;
    }
    const nodes = try future.await(io);

    queue.close(io);
    while (queue.getOne(io)) |event| {
        try events.append(allocator, event);
    } else |err| switch (err) {
        error.Closed => {},
        error.Canceled => |e| return e,
    }

    return .{ .nodes = nodes, .events = events.items };
}

pub fn expectNoErrors(events: []const Event) !void {
    for (events) |event| switch (event) {
        .node_scanning_finished => |finished| if (finished.err != null) return error.TestUnexpectedResult,
        .entry_scanning_finished => |finished| if (finished.err != null) return error.TestUnexpectedResult,
        else => {},
    };
}

pub fn expectDoneLast(events: []const Event) !void {
    try std.testing.expect(events.len > 0 and events[events.len - 1] == .done);
}

pub const Dirs = struct {
    allocator: Allocator,
    src: []const u8,
    dst: []const u8,

    pub fn rebaseTraversal(self: Dirs, nodes: []const traversal.Node) Allocator.Error![]const traversal.Node {
        const rebased = try self.allocator.alloc(traversal.Node, nodes.len);
        for (rebased, nodes) |*target, node| target.* = switch (node) {
            .directory => |directory| .{ .directory = .{
                .dst = try join(self.allocator, self.dst, directory.dst),
                .nodes = try self.rebaseTraversal(directory.nodes),
            } },
            .leaf => |leaf| .{ .leaf = .{
                .index = leaf.index,
                .src = try join(self.allocator, self.src, leaf.src),
                .dst = try join(self.allocator, self.dst, leaf.dst),
            } },
        };
        return rebased;
    }

    pub fn rebaseNodes(self: Dirs, nodes: []const Node) Allocator.Error![]const Node {
        const rebased = try self.allocator.alloc(Node, nodes.len);
        for (rebased, nodes) |*target, node| target.* = switch (node) {
            .ensure_directory => |directory| .{ .ensure_directory = .{
                .dst = try join(self.allocator, self.dst, directory.dst),
                .nodes = try self.rebaseNodes(directory.nodes),
            } },
            .replace_file => |file| .{ .replace_file = .{
                .index = file.index,
                .src = try join(self.allocator, self.src, file.src),
                .dst = try join(self.allocator, self.dst, file.dst),
            } },
            .replace_directory => |directory| .{ .replace_directory = .{
                .index = directory.index,
                .src = try join(self.allocator, self.src, directory.src),
                .dst = try join(self.allocator, self.dst, directory.dst),
                .entries = try self.rebaseEntries(directory.entries),
            } },
        };
        return rebased;
    }

    fn rebaseEntries(self: Dirs, entries: []const Entry) Allocator.Error![]const Entry {
        const rebased = try self.allocator.alloc(Entry, entries.len);
        for (rebased, entries) |*target, entry| target.* = switch (entry) {
            .directory => |directory| .{ .directory = .{
                .dst = try join(self.allocator, self.dst, directory.dst),
                .entries = try self.rebaseEntries(directory.entries),
            } },
            .file => |file| .{ .file = .{
                .src = try join(self.allocator, self.src, file.src),
                .dst = try join(self.allocator, self.dst, file.dst),
            } },
            .unknown => |unknown| .{ .unknown = .{
                .src = try join(self.allocator, self.src, unknown.src),
                .dst = try join(self.allocator, self.dst, unknown.dst),
            } },
        };
        return rebased;
    }
};

fn join(allocator: Allocator, base: []const u8, sub_path: []const u8) Allocator.Error![]const u8 {
    return std.fs.path.join(allocator, &.{ base, sub_path });
}
