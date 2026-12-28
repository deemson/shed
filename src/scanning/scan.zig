const std = @import("std");
const Allocator = std.mem.Allocator;
const Io = std.Io;
const traversal = @import("../traversal.zig");
const IndexSegment = @import("../base.zig").IndexSegment;
const manifest_testing = @import("../manifest/testing.zig");
const join = @import("../traversal/testing.zig").join;
const model = @import("model.zig");
const Event = model.Event;
const Node = model.Node;
const Scanner = @import("Scanner.zig");
const testing = @import("testing.zig");

pub fn scan(
    arena: Allocator,
    gpa: Allocator,
    io: Io,
    events: *Io.Queue(Event),
    roots: []const traversal.Node,
) Scanner.ScanError![]const Node {
    const scanner: Scanner = .{ .arena = arena, .gpa = gpa, .io = io, .events = events };
    return scanner.scan(roots);
}

test "scans mixed roots and nested directory contents" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const allocator = arena.allocator();
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    inline for (.{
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
    }) |path| try manifest_testing.write(tmp.dir, "src/" ++ path, path);

    const directory = try tmp.dir.realPathFileAlloc(std.testing.io, ".", allocator);
    const src = try join(allocator, directory, "src");
    const dst = try join(allocator, directory, "dst");

    const dirs: testing.Dirs = .{ .allocator = allocator, .src = src, .dst = dst };

    const actual = try testing.scanAndCollect(allocator, try dirs.rebaseTraversal(&.{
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

    try testing.expectNoErrors(actual.events);
    try testing.expectDoneLast(actual.events);

    const expected = try dirs.rebaseNodes(&.{
        .{ .ensure_directory = .{ .dst = "dir1", .nodes = &.{
            .{ .ensure_directory = .{ .dst = "dir1/dir11", .nodes = &.{
                .{ .replace_directory = .{ .index = .{ .manifest = &.{0}, .item = &.{ 0, 0, 0 } }, .src = "dir1/dir11/dir111", .dst = "dir1/dir11/dir111", .entries = &.{
                    .{ .file = .{ .src = "dir1/dir11/dir111/file1111", .dst = "dir1/dir11/dir111/file1111" } },
                    .{ .file = .{ .src = "dir1/dir11/dir111/file1112", .dst = "dir1/dir11/dir111/file1112" } },
                } } },
                .{ .replace_file = .{ .index = .{ .manifest = &.{0}, .item = &.{ 0, 0, 1 } }, .src = "dir1/dir11/file111", .dst = "dir1/dir11/file111" } },
                .{ .replace_file = .{ .index = .{ .manifest = &.{0}, .item = &.{ 0, 0, 2 } }, .src = "dir1/dir11/file112", .dst = "dir1/dir11/file112" } },
            } } },
            .{ .replace_directory = .{ .index = .{ .manifest = &.{0}, .item = &.{ 0, 1 } }, .src = "dir1/dir12", .dst = "dir1/dir12", .entries = &.{
                .{ .directory = .{ .dst = "dir1/dir12/dir121", .entries = &.{
                    .{ .file = .{ .src = "dir1/dir12/dir121/file1211", .dst = "dir1/dir12/dir121/file1211" } },
                    .{ .file = .{ .src = "dir1/dir12/dir121/file1212", .dst = "dir1/dir12/dir121/file1212" } },
                } } },
                .{ .directory = .{ .dst = "dir1/dir12/dir122", .entries = &.{
                    .{ .file = .{ .src = "dir1/dir12/dir122/file1221", .dst = "dir1/dir12/dir122/file1221" } },
                    .{ .file = .{ .src = "dir1/dir12/dir122/file1222", .dst = "dir1/dir12/dir122/file1222" } },
                } } },
                .{ .file = .{ .src = "dir1/dir12/file121", .dst = "dir1/dir12/file121" } },
                .{ .file = .{ .src = "dir1/dir12/file122", .dst = "dir1/dir12/file122" } },
            } } },
            .{ .replace_file = .{ .index = .{ .manifest = &.{0}, .item = &.{ 0, 2 } }, .src = "dir1/file11", .dst = "dir1/file11" } },
            .{ .replace_file = .{ .index = .{ .manifest = &.{0}, .item = &.{ 0, 3 } }, .src = "dir1/file12", .dst = "dir1/file12" } },
        } } },
        .{ .replace_directory = .{ .index = .{ .manifest = &.{0}, .item = &.{1} }, .src = "dir2", .dst = "dir2", .entries = &.{
            .{ .directory = .{ .dst = "dir2/dir21", .entries = &.{
                .{ .file = .{ .src = "dir2/dir21/file211", .dst = "dir2/dir21/file211" } },
                .{ .file = .{ .src = "dir2/dir21/file212", .dst = "dir2/dir21/file212" } },
            } } },
            .{ .directory = .{ .dst = "dir2/dir22", .entries = &.{
                .{ .file = .{ .src = "dir2/dir22/file221", .dst = "dir2/dir22/file221" } },
                .{ .file = .{ .src = "dir2/dir22/file222", .dst = "dir2/dir22/file222" } },
            } } },
            .{ .file = .{ .src = "dir2/file21", .dst = "dir2/file21" } },
            .{ .file = .{ .src = "dir2/file22", .dst = "dir2/file22" } },
        } } },
        .{ .replace_file = .{ .index = .{ .manifest = &.{0}, .item = &.{2} }, .src = "file1", .dst = "file1" } },
        .{ .replace_file = .{ .index = .{ .manifest = &.{0}, .item = &.{3} }, .src = "file2", .dst = "file2" } },
    });

    try std.testing.expectEqualDeep(expected, actual.nodes);
}

test "scans a directory item with an unreadable second entry" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const allocator = arena.allocator();
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    inline for (.{ "dir/a", "dir/b/file", "dir/c" }) |path| {
        try manifest_testing.write(tmp.dir, "src/" ++ path, path);
    }
    try tmp.dir.setFilePermissions(std.testing.io, "src/dir/b", .fromMode(0o000), .{});
    defer tmp.dir.setFilePermissions(std.testing.io, "src/dir/b", .fromMode(0o755), .{}) catch {};

    const directory = try tmp.dir.realPathFileAlloc(std.testing.io, ".", allocator);
    const src = try join(allocator, directory, "src");
    const dst = try join(allocator, directory, "dst");

    const dirs: testing.Dirs = .{ .allocator = allocator, .src = src, .dst = dst };

    const actual = try testing.scanAndCollect(allocator, try dirs.rebaseTraversal(&.{
        .{ .leaf = .{ .index = .{ .manifest = &.{0}, .item = &.{0} }, .src = "dir", .dst = "dir" } },
    }));

    try testing.expectDoneLast(actual.events);
    var found = false;
    for (actual.events) |event| switch (event) {
        .entry_scanning_finished => |finished| if (std.mem.eql(IndexSegment, finished.index.entry, &.{1})) {
            if (finished.err) |err| found = found or err == .read_dir_io;
        },
        else => {},
    };
    try std.testing.expect(found);

    const expected = try dirs.rebaseNodes(&.{
        .{ .replace_directory = .{ .index = .{ .manifest = &.{0}, .item = &.{0} }, .src = "dir", .dst = "dir", .entries = &.{
            .{ .file = .{ .src = "dir/a", .dst = "dir/a" } },
            .{ .unknown = .{ .src = "dir/b", .dst = "dir/b" } },
            .{ .file = .{ .src = "dir/c", .dst = "dir/c" } },
        } } },
    });

    try std.testing.expectEqualDeep(expected, actual.nodes);
}
