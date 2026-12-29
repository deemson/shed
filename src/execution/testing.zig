const std = @import("std");
const Allocator = std.mem.Allocator;
const Io = std.Io;
const scanning = @import("../scanning.zig");
const Event = @import("model.zig").Event;
const execute = @import("execute.zig").execute;

pub fn executeAndCollect(allocator: Allocator, dry: bool, nodes: []const scanning.Node) ![]const Event {
    const io = std.testing.io;
    var buffer: [1]Event = undefined;
    var queue: Io.Queue(Event) = .init(&buffer);

    var future = try io.concurrent(execute, .{ allocator, std.testing.allocator, io, &queue, dry, nodes });

    var events: std.ArrayList(Event) = .empty;
    while (true) {
        const event = try queue.getOne(io);
        try events.append(allocator, event);
        if (event == .done) break;
    }
    try future.await(io);

    queue.close(io);
    while (queue.getOne(io)) |event| {
        try events.append(allocator, event);
    } else |err| switch (err) {
        error.Closed => {},
        error.Canceled => |e| return e,
    }

    return events.items;
}

pub fn expectNoErrors(events: []const Event) !void {
    for (events) |event| switch (event) {
        .ensure_finished => |finished| if (finished.err != null) return error.TestUnexpectedResult,
        .replace_finished => |finished| if (finished.err != null) return error.TestUnexpectedResult,
        .entry_finished => |finished| if (finished.err != null) return error.TestUnexpectedResult,
        else => {},
    };
}

pub fn expectDoneLast(events: []const Event) !void {
    try std.testing.expect(events.len > 0 and events[events.len - 1] == .done);
}

pub fn expectFile(dir: Io.Dir, sub_path: []const u8) !void {
    const stat = try dir.statFile(std.testing.io, sub_path, .{});
    try std.testing.expect(stat.kind == .file);
}
