const std = @import("std");

pub const Diagnostic = @import("yaml/Diagnostic.zig");
pub const fromSliceLeaky = @import("yaml/parse.zig").fromSliceLeaky;

const TestItem = struct {
    name: []const u8,
    note: ?[]const u8 = null,
    children: ?[]const TestNode = null,
};

const TestNode = union(enum) {
    text: []const u8,
    item: TestItem,
};

const TestRoot = struct {
    title: ?[]const u8 = null,
    tags: []const []const u8 = &.{},
    nodes: []const TestNode = &.{},
};

fn expectParsed(comptime T: type, expected: T, text: []const u8) !void {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    var diagnostics: std.ArrayList(Diagnostic) = .empty;

    const actual = try fromSliceLeaky(T, arena.allocator(), text, &diagnostics);
    try std.testing.expectEqualDeep(expected, actual);
    try std.testing.expectEqual(0, diagnostics.items.len);
}

fn expectDiagnostics(comptime T: type, expected: []const Diagnostic, text: []const u8) !void {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    var diagnostics: std.ArrayList(Diagnostic) = .empty;

    try std.testing.expectError(
        error.InvalidYaml,
        fromSliceLeaky(T, arena.allocator(), text, &diagnostics),
    );
    try std.testing.expectEqualDeep(expected, @as([]const Diagnostic, diagnostics.items));
}

test "parses nested values" {
    try expectParsed(TestRoot, .{
        .title = "some title",
        .tags = &.{ "a", "5" },
        .nodes = &.{
            .{ .text = "plain" },
            .{ .item = .{
                .name = "outer",
                .note = "some note",
                .children = &.{
                    .{ .text = "inner text" },
                    .{ .item = .{ .name = "inner" } },
                },
            } },
        },
    },
        \\title: some title
        \\tags: [a, 5]
        \\nodes:
        \\  - plain
        \\  - name: outer
        \\    note: some note
        \\    children:
        \\      - inner text
        \\      - name: inner
    );
}

test "fills defaults" {
    try expectParsed(TestRoot, .{}, "{}");
}

test "parses null and empty values" {
    try expectParsed(TestRoot, .{}, "title: null");
    try expectParsed(TestRoot, .{}, "title: ~");
    try expectParsed(TestRoot, .{}, "title:\ntags:\nnodes:");
    try expectParsed(TestRoot, .{ .title = "null" }, "title: 'null'");
    try expectParsed(TestRoot, .{ .title = "" }, "title: ''");
}

test "resolves aliases" {
    try expectParsed(
        TestRoot,
        .{ .title = "x", .tags = &.{ "x", "x" } },
        "title: &a x\ntags: [*a, *a]",
    );
}

test "rejects empty text" {
    try expectDiagnostics(TestRoot, &.{.{ .message = "document is empty" }}, "");
}

test "rejects invalid syntax" {
    try expectDiagnostics(TestRoot, &.{
        .{ .line = 1, .column = 0, .message = "did not find expected node content" },
    }, "[");
    try expectDiagnostics(TestRoot, &.{.{ .message = "invalid leading UTF-8 octet" }}, "\xff");
}

test "rejects a wrong root type" {
    try expectDiagnostics(TestRoot, &.{
        .{ .message = "invalid type: string \"bad\", expected an object" },
    }, "bad");
}

test "reports every error" {
    try expectDiagnostics(TestRoot, &.{
        .{
            .line = 0,
            .column = 7,
            .path = &.{.{ .field = "title" }},
            .message = "invalid type: sequence, expected a string",
        },
        .{ .line = 1, .column = 0, .message = "duplicate field `title`" },
        .{
            .line = 2,
            .column = 0,
            .message = "unknown field `nope`, expected one of `title`, `tags`, `nodes`",
        },
        .{
            .line = 3,
            .column = 0,
            .message = "invalid type: sequence, expected field identifier",
        },
        .{
            .line = 4,
            .column = 6,
            .path = &.{.{ .field = "tags" }},
            .message = "invalid type: unit value, expected a sequence",
        },
        .{
            .line = 6,
            .column = 4,
            .path = &.{ .{ .field = "nodes" }, .{ .index = 0 } },
            .message = "invalid type: sequence, expected a string or an object",
        },
        .{
            .line = 7,
            .column = 10,
            .path = &.{ .{ .field = "nodes" }, .{ .index = 1 }, .{ .field = "name" } },
            .message = "invalid type: unit value, expected a string",
        },
        .{
            .line = 8,
            .column = 4,
            .path = &.{ .{ .field = "nodes" }, .{ .index = 2 } },
            .message = "missing field `name`",
        },
    },
        \\title: [x]
        \\title: again
        \\nope: 1
        \\[k]: 1
        \\tags: null
        \\nodes:
        \\  - [x]
        \\  - name: ~
        \\  - note: x
    );
}

test "stops at an alias cycle" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    var diagnostics: std.ArrayList(Diagnostic) = .empty;

    try std.testing.expectError(error.InvalidYaml, fromSliceLeaky(
        TestRoot,
        arena.allocator(),
        "nodes: &a\n- {name: x, children: *a}\n- {name: y, children: *a}",
        &diagnostics,
    ));
    try std.testing.expectEqual(1, diagnostics.items.len);
    try std.testing.expectEqualStrings("recursion limit exceeded", diagnostics.items[0].message);
}
