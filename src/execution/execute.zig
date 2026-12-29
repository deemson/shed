const std = @import("std");
const Allocator = std.mem.Allocator;
const Io = std.Io;
const scanning = @import("../scanning.zig");
const Event = @import("model.zig").Event;
const Executor = @import("Executor.zig");
const manifest_testing = @import("../manifest/testing.zig");
const join = @import("../traversal/testing.zig").join;
const scanning_testing = @import("../scanning/testing.zig");
const testing = @import("testing.zig");

pub fn execute(
    arena: Allocator,
    gpa: Allocator,
    io: Io,
    events: *Io.Queue(Event),
    dry: bool,
    nodes: []const scanning.Node,
) Executor.ExecuteError!void {
    const executor: Executor = .{ .arena = arena, .gpa = gpa, .io = io, .events = events, .dry = dry };
    return executor.execute(nodes);
}

test "executes scanned nodes" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const allocator = arena.allocator();
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    const paths = .{
        "dir1/dir11/dir111/file1111",
        "dir1/dir11/dir111/file1112",
        "dir1/dir11/file111",
        "dir1/dir11/file112",
        "dir1/file11",
        "dir1/file12",
        "dir1/dir12/dir121/file1211",
        "dir1/dir12/dir121/file1212",
        "dir1/dir12/dir122/file1221",
        "dir1/dir12/dir122/file1222",
        "dir1/dir12/file121",
        "dir1/dir12/file122",
        "dir2/dir21/file211",
        "dir2/dir21/file212",
        "dir2/dir22/file221",
        "dir2/dir22/file222",
        "dir2/file21",
        "dir2/file22",
        "file1",
        "file2",
    };
    inline for (paths) |path| try manifest_testing.write(tmp.dir, "src/" ++ path, path);

    const directory = try tmp.dir.realPathFileAlloc(std.testing.io, ".", allocator);
    const src = try join(allocator, directory, "src");
    const dst = try join(allocator, directory, "dst");

    const dirs: scanning_testing.Dirs = .{ .allocator = allocator, .src = src, .dst = dst };

    const scanned = try scanning_testing.scanAndCollect(allocator, try dirs.rebaseTraversal(&.{
        .{ .directory = .{ .dst = "dir1", .nodes = &.{
            .{ .directory = .{ .dst = "dir1/dir11", .nodes = &.{
                .{ .leaf = .{ .index = .{ .manifest = &.{0}, .item = &.{ 0, 0, 0 } }, .src = "dir1/dir11/dir111", .dst = "dir1/dir11/dir111" } },
                .{ .leaf = .{ .index = .{ .manifest = &.{0}, .item = &.{ 0, 0, 1 } }, .src = "dir1/dir11/file111", .dst = "dir1/dir11/file111" } },
                .{ .leaf = .{ .index = .{ .manifest = &.{0}, .item = &.{ 0, 0, 2 } }, .src = "dir1/dir11/file112", .dst = "dir1/dir11/file112" } },
            } } },
            .{ .leaf = .{ .index = .{ .manifest = &.{0}, .item = &.{ 0, 1 } }, .src = "dir1/dir12", .dst = "dir1/dir12" } },
            .{ .leaf = .{ .index = .{ .manifest = &.{0}, .item = &.{ 0, 2 } }, .src = "dir1/file11", .dst = "dir1/file11" } },
            .{ .leaf = .{ .index = .{ .manifest = &.{0}, .item = &.{ 0, 3 } }, .src = "dir1/file12", .dst = "dir1/file12" } },
        } } },
        .{ .leaf = .{ .index = .{ .manifest = &.{0}, .item = &.{1} }, .src = "dir2", .dst = "dir2" } },
        .{ .leaf = .{ .index = .{ .manifest = &.{0}, .item = &.{2} }, .src = "file1", .dst = "file1" } },
        .{ .leaf = .{ .index = .{ .manifest = &.{0}, .item = &.{3} }, .src = "file2", .dst = "file2" } },
    }));

    try scanning_testing.expectNoErrors(scanned.events);
    try scanning_testing.expectDoneLast(scanned.events);

    const events = try testing.executeAndCollect(allocator, false, scanned.nodes);

    try testing.expectNoErrors(events);
    try testing.expectDoneLast(events);

    inline for (paths) |path| try testing.expectFile(tmp.dir, "dst/" ++ path);
}

test "skips a directory with an unknown entry" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const allocator = arena.allocator();
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    const dst_paths = .{ "dir/a", "dir/b" };
    try manifest_testing.write(tmp.dir, "src/dir/a", "dir/a");
    inline for (dst_paths) |path| try manifest_testing.write(tmp.dir, "dst/" ++ path, path);

    const directory = try tmp.dir.realPathFileAlloc(std.testing.io, ".", allocator);
    const src = try join(allocator, directory, "src");
    const dst = try join(allocator, directory, "dst");

    const dirs: scanning_testing.Dirs = .{ .allocator = allocator, .src = src, .dst = dst };

    const events = try testing.executeAndCollect(allocator, false, try dirs.rebaseNodes(&.{
        .{ .replace_directory = .{ .index = .{ .manifest = &.{0}, .item = &.{0} }, .src = "dir", .dst = "dir", .entries = &.{
            .{ .file = .{ .src = "dir/a", .dst = "dir/a" } },
            .{ .unknown = .{ .src = "dir/b", .dst = "dir/b" } },
        } } },
    }));

    try std.testing.expect(events.len == 1 and events[0] == .done);

    inline for (dst_paths) |path| try testing.expectFile(tmp.dir, "dst/" ++ path);
}

test "skips a directory with a nested unknown entry" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const allocator = arena.allocator();
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    const dst_paths = .{ "dir/a", "dir/sub/b" };
    try manifest_testing.write(tmp.dir, "src/dir/a", "dir/a");
    inline for (dst_paths) |path| try manifest_testing.write(tmp.dir, "dst/" ++ path, path);

    const directory = try tmp.dir.realPathFileAlloc(std.testing.io, ".", allocator);
    const src = try join(allocator, directory, "src");
    const dst = try join(allocator, directory, "dst");

    const dirs: scanning_testing.Dirs = .{ .allocator = allocator, .src = src, .dst = dst };

    const events = try testing.executeAndCollect(allocator, false, try dirs.rebaseNodes(&.{
        .{ .replace_directory = .{ .index = .{ .manifest = &.{0}, .item = &.{0} }, .src = "dir", .dst = "dir", .entries = &.{
            .{ .file = .{ .src = "dir/a", .dst = "dir/a" } },
            .{ .directory = .{ .dst = "dir/sub", .entries = &.{
                .{ .unknown = .{ .src = "dir/sub/b", .dst = "dir/sub/b" } },
            } } },
        } } },
    }));

    try std.testing.expect(events.len == 1 and events[0] == .done);

    inline for (dst_paths) |path| try testing.expectFile(tmp.dir, "dst/" ++ path);
}
