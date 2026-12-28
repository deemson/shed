const std = @import("std");
const Allocator = std.mem.Allocator;
const Io = std.Io;
const model = @import("model.zig");
const Error = model.Error;
const Event = model.Event;
const Manifest = model.Manifest;
const Index = @import("../base.zig").Index;
const IndexSegment = @import("../base.zig").IndexSegment;
const Input = @import("Resolver.zig").Input;
const resolve = @import("resolve.zig").resolve;

pub const Resolved = struct {
    manifests: []const Manifest,
    events: []const Event,
};

pub fn write(dir: Io.Dir, sub_path: []const u8, data: []const u8) !void {
    const io = std.testing.io;
    if (std.fs.path.dirname(sub_path)) |parent| try dir.createDirPath(io, parent);
    try dir.writeFile(io, .{ .sub_path = sub_path, .data = data });
}

pub fn writeManifest(allocator: Allocator, dir: Io.Dir, name: []const u8, text: []const u8) ![]const u8 {
    const sub_path = try std.fmt.allocPrint(allocator, "{s}.yaml", .{name});
    try write(dir, sub_path, text);
    return dir.realPathFileAlloc(std.testing.io, sub_path, allocator);
}

pub fn expectNoErrors(events: []const Event) !void {
    for (events) |event| switch (event) {
        .resolution_finished => |finished| if (finished.err != null) return error.TestUnexpectedResult,
        else => {},
    };
}

pub fn expectDoneLast(events: []const Event) !void {
    try std.testing.expect(events.len > 0 and events[events.len - 1] == .done);
}

pub fn resolveAndCollect(allocator: Allocator, inputs: []const Input) !Resolved {
    const io = std.testing.io;
    var buffer: [1]Event = undefined;
    var queue: Io.Queue(Event) = .init(&buffer);

    var future = try io.concurrent(resolve, .{ allocator, std.testing.allocator, io, &queue, inputs });

    var events: std.ArrayList(Event) = .empty;
    while (true) {
        const event = try queue.getOne(io);
        try events.append(allocator, event);
        if (event == .done) break;
    }
    const manifests = try future.await(io);

    queue.close(io);
    while (queue.getOne(io)) |event| {
        try events.append(allocator, event);
    } else |err| switch (err) {
        error.Closed => {},
        error.Canceled => |e| return e,
    }

    return .{ .manifests = manifests, .events = events.items };
}

pub fn expectStarted(events: []const Event, index: Index) !void {
    for (events) |event| switch (event) {
        .resolution_started => |started| if (std.mem.eql(IndexSegment, started.index, index)) return,
        else => {},
    };
    return error.TestUnexpectedResult;
}

pub fn expectResolved(events: []const Event, index: Index) !void {
    for (events) |event| switch (event) {
        .resolution_finished => |finished| if (std.mem.eql(IndexSegment, finished.index, index) and finished.err == null) return,
        else => {},
    };
    return error.TestUnexpectedResult;
}

pub fn finishedError(events: []const Event, index: Index) !Error {
    for (events) |event| switch (event) {
        .resolution_finished => |finished| if (std.mem.eql(IndexSegment, finished.index, index)) {
            return finished.err orelse error.TestUnexpectedResult;
        },
        else => {},
    };
    return error.TestUnexpectedResult;
}
