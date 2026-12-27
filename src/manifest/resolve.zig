const std = @import("std");
const Allocator = std.mem.Allocator;
const Io = std.Io;
const model = @import("model.zig");
const Error = model.Error;
const Event = model.Event;
const Manifest = model.Manifest;
const Resolver = @import("Resolver.zig");
const testing = @import("testing.zig");

pub fn resolve(
    allocator: Allocator,
    scratch: Allocator,
    io: Io,
    events: *Io.Queue(Event),
    inputs: []const Resolver.Input,
) Resolver.ResolveError![]const Manifest {
    const resolver: Resolver = .{ .allocator = allocator, .scratch = scratch, .io = io, .events = events };
    return resolver.resolve(inputs);
}

test "resolves two simple manifests" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const allocator = arena.allocator();
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    const parent_path = try testing.writeManifest(allocator, tmp.dir, "parent",
        \\path: parent-path
        \\shed: parent-shed
        \\include:
        \\  - child
        \\items:
        \\  - path: parent-item-path
        \\    shed: parent-item-shed
        \\
    );
    const child_path = try testing.writeManifest(allocator, tmp.dir, "child",
        \\path: child-path
        \\shed: child-shed
        \\items:
        \\  - child-item-string
        \\
    );

    const actual = try testing.resolveAndCollect(allocator, &.{.{ .name = "parent", .path = parent_path }});

    const expected: []const Manifest = &.{.{
        .name = "parent",
        .location = parent_path,
        .path = "parent-path",
        .shed = "parent-shed",
        .manifests = &.{.{
            .name = "child",
            .location = child_path,
            .path = "child-path",
            .shed = "child-shed",
            .items = &.{.{ .path = "child-item-string" }},
        }},
        .items = &.{.{ .item = .{ .path = "parent-item-path", .shed = "parent-item-shed" } }},
    }};

    try testing.expectStarted(actual.events, &.{0});
    try testing.expectStarted(actual.events, &.{ 0, 0 });
    try testing.expectResolved(actual.events, &.{0});
    try testing.expectResolved(actual.events, &.{ 0, 0 });
    try testing.expectNoErrors(actual.events);
    try testing.expectDoneLast(actual.events);
    try std.testing.expectEqualDeep(expected, actual.manifests);
}

test "preserves a placeholder for read errors" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const allocator = arena.allocator();
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    const directory = try tmp.dir.realPathFileAlloc(std.testing.io, ".", allocator);
    const missing_path = try std.fs.path.join(allocator, &.{ directory, "missing.yaml" });

    const actual = try testing.resolveAndCollect(allocator, &.{.{ .name = "missing", .path = missing_path }});

    const expected: []const Manifest = &.{.{ .name = "missing", .location = missing_path }};
    try std.testing.expectEqualDeep(expected, actual.manifests);
    try std.testing.expectEqualDeep(@as(Error, .not_found), try testing.finishedError(actual.events, &.{0}));
    try testing.expectDoneLast(actual.events);
}

test "reports the start and end of a cycle" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const allocator = arena.allocator();
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    const m1_path = try testing.writeManifest(allocator, tmp.dir, "m1",
        \\include:
        \\  - m2
        \\
    );
    const m2_path = try testing.writeManifest(allocator, tmp.dir, "m2",
        \\include:
        \\  - m3
        \\
    );
    const m3_path = try testing.writeManifest(allocator, tmp.dir, "m3",
        \\include:
        \\  - m1
        \\
    );

    const actual = try testing.resolveAndCollect(allocator, &.{.{ .name = "m1", .path = m1_path }});

    const expected: []const Manifest = &.{.{
        .name = "m1",
        .location = m1_path,
        .manifests = &.{.{
            .name = "m2",
            .location = m2_path,
            .manifests = &.{.{
                .name = "m3",
                .location = m3_path,
                .manifests = &.{.{ .name = "m1", .location = m1_path }},
            }},
        }},
    }};

    try std.testing.expectEqualDeep(
        Error{ .cycle = .{ .start_index = &.{0} } },
        try testing.finishedError(actual.events, &.{ 0, 0, 0, 0 }),
    );
    try testing.expectDoneLast(actual.events);
    try std.testing.expectEqualDeep(expected, actual.manifests);
}

test "starts the resolution of an absent include before it finishes" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const allocator = arena.allocator();
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    const root_path = try testing.writeManifest(allocator, tmp.dir, "root",
        \\include:
        \\  - absent
        \\
    );

    const actual = try testing.resolveAndCollect(allocator, &.{.{ .name = "root", .path = root_path }});

    var include_events: std.ArrayList(Event) = .empty;
    for (actual.events) |event| switch (event) {
        .resolution_started => |started| if (std.mem.eql(usize, started.index, &.{ 0, 0 })) {
            try include_events.append(allocator, event);
        },
        .resolution_finished => |finished| if (std.mem.eql(usize, finished.index, &.{ 0, 0 })) {
            try include_events.append(allocator, event);
        },
        .done => {},
    };

    const expected: []const Event = &.{
        .{ .resolution_started = .{ .index = &.{ 0, 0 } } },
        .{ .resolution_finished = .{ .index = &.{ 0, 0 }, .err = .not_found } },
    };
    try std.testing.expectEqualDeep(expected, @as([]const Event, include_events.items));
    try testing.expectDoneLast(actual.events);
}
