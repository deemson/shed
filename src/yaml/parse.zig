const std = @import("std");
const Allocator = std.mem.Allocator;
const c = @import("yaml_c");
const Diagnostic = @import("Diagnostic.zig");
const Document = @import("Document.zig");

pub const Error = Document.Error;

const max_depth = 128;

pub fn Result(comptime T: type) type {
    return union(enum) {
        value: T,
        diagnostics: []const Diagnostic,
    };
}

pub fn Parsed(comptime T: type) type {
    return struct {
        arena: *std.heap.ArenaAllocator,
        result: Result(T),

        pub fn deinit(self: @This()) void {
            destroyArena(self.arena);
        }
    };
}

pub fn fromSlice(comptime T: type, allocator: Allocator, text: []const u8) Allocator.Error!Parsed(T) {
    const value_arena = try createArena(allocator);
    errdefer destroyArena(value_arena);
    const diagnostic_arena = try createArena(allocator);
    errdefer destroyArena(diagnostic_arena);

    const result = try decode(T, value_arena.allocator(), diagnostic_arena.allocator(), allocator, text);
    switch (result) {
        .value => {
            destroyArena(diagnostic_arena);
            return .{ .arena = value_arena, .result = result };
        },
        .diagnostics => {
            destroyArena(value_arena);
            return .{ .arena = diagnostic_arena, .result = result };
        },
    }
}

pub fn fromSliceLeaky(comptime T: type, allocator: Allocator, text: []const u8) Allocator.Error!Result(T) {
    return decode(T, allocator, allocator, allocator, text);
}

fn createArena(allocator: Allocator) Allocator.Error!*std.heap.ArenaAllocator {
    const arena = try allocator.create(std.heap.ArenaAllocator);
    arena.* = .init(allocator);
    return arena;
}

fn destroyArena(arena: *std.heap.ArenaAllocator) void {
    const allocator = arena.child_allocator;
    arena.deinit();
    allocator.destroy(arena);
}

fn decode(
    comptime T: type,
    value_allocator: Allocator,
    diagnostic_allocator: Allocator,
    scratch: Allocator,
    text: []const u8,
) Allocator.Error!Result(T) {
    var diagnostic: Diagnostic = .{};
    var document = Document.init(text, &diagnostic) catch |err| switch (err) {
        error.InvalidYaml => return .{ .diagnostics = try diagnostic_allocator.dupe(Diagnostic, &.{diagnostic}) },
        error.OutOfMemory => |e| return e,
    };
    defer document.deinit();

    const root = document.root() orelse {
        return .{ .diagnostics = try diagnostic_allocator.dupe(Diagnostic, &.{.{ .message = "document is empty" }}) };
    };

    var parser: Parser = .{
        .value_allocator = value_allocator,
        .diagnostic_allocator = diagnostic_allocator,
        .scratch = scratch,
        .document = &document,
    };
    defer parser.diagnostics.deinit(scratch);
    defer parser.path.deinit(scratch);
    var value: T = undefined;
    parser.parseInto(root, &value) catch |err| switch (err) {
        error.InvalidYaml, error.TooDeep => return .{
            .diagnostics = try diagnostic_allocator.dupe(Diagnostic, parser.diagnostics.items),
        },
        error.OutOfMemory => |e| return e,
    };
    return .{ .value = value };
}

const Parser = struct {
    value_allocator: Allocator,
    diagnostic_allocator: Allocator,
    scratch: Allocator,
    document: *Document,
    diagnostics: std.ArrayList(Diagnostic) = .empty,
    path: std.ArrayList(Diagnostic.PathSegment) = .empty,

    const ParseError = Error || error{TooDeep};

    fn parseInto(self: *Parser, node: *const c.yaml_node_t, out: anytype) ParseError!void {
        if (self.path.items.len > max_depth) {
            try self.report(node, "nested too deeply", .{});
            return error.TooDeep;
        }

        const T = @TypeOf(out.*);
        if (T == []const u8) {
            out.* = try self.parseString(node);
            return;
        }
        switch (@typeInfo(T)) {
            .@"struct" => out.* = try self.parseStruct(T, node),
            .@"union" => out.* = try self.parseUnion(T, node),
            .optional => |info| if (isNull(node)) {
                out.* = null;
            } else {
                var some: info.child = undefined;
                try self.parseInto(node, &some);
                out.* = some;
            },
            .pointer => |info| switch (info.size) {
                .slice => out.* = try self.parseSlice(info.child, node),
                else => @compileError("cannot parse YAML into " ++ @typeName(T)),
            },
            else => @compileError("cannot parse YAML into " ++ @typeName(T)),
        }
    }

    fn parseString(self: *Parser, node: *const c.yaml_node_t) ParseError![]const u8 {
        if (node.type != c.YAML_SCALAR_NODE or isNull(node)) return self.failType(node, comptime expectedType([]const u8));
        return self.value_allocator.dupe(u8, scalarText(node));
    }

    fn parseSlice(self: *Parser, comptime T: type, node: *const c.yaml_node_t) ParseError![]const T {
        if (isNull(node) and scalarText(node).len == 0) return &.{};
        if (node.type != c.YAML_SEQUENCE_NODE) return self.failType(node, comptime expectedType([]const T));

        const items = node.data.sequence.items;
        const indexes = items.start[0 .. items.top - items.start];
        const slice = try self.value_allocator.alloc(T, indexes.len);
        var failed = false;
        for (indexes, slice, 0..) |index, *item, i| {
            try self.path.append(self.scratch, .{ .index = i });
            defer _ = self.path.pop();
            self.parseInto(self.document.node(index), item) catch |err| switch (err) {
                error.InvalidYaml => failed = true,
                error.OutOfMemory, error.TooDeep => return err,
            };
        }

        if (failed) return error.InvalidYaml;
        return slice;
    }

    fn parseStruct(self: *Parser, comptime T: type, node: *const c.yaml_node_t) ParseError!T {
        if (node.type != c.YAML_MAPPING_NODE) return self.failType(node, comptime expectedType(T));

        const info = @typeInfo(T).@"struct";
        var value: T = undefined;
        var fields_seen: [info.field_names.len]bool = @splat(false);
        var failed = false;

        const pairs = node.data.mapping.pairs;
        for (pairs.start[0 .. pairs.top - pairs.start]) |pair| {
            self.parseField(T, pair, &value, &fields_seen) catch |err| switch (err) {
                error.InvalidYaml => failed = true,
                error.OutOfMemory, error.TooDeep => return err,
            };
        }

        inline for (
            info.field_names,
            info.field_types,
            info.field_attrs,
            0..,
        ) |field_name, field_type, field_attrs, i| {
            if (!fields_seen[i]) {
                if (field_attrs.defaultValue(field_type)) |default| {
                    @field(value, field_name) = default;
                } else {
                    try self.report(node, "missing field `{s}`", .{field_name});
                    failed = true;
                }
            }
        }

        if (failed) return error.InvalidYaml;
        return value;
    }

    fn parseField(
        self: *Parser,
        comptime T: type,
        pair: c.yaml_node_pair_t,
        out: *T,
        fields_seen: []bool,
    ) ParseError!void {
        const key = self.document.node(pair.key);
        if (key.type != c.YAML_SCALAR_NODE) return self.failType(key, "a field name");
        const name = scalarText(key);

        inline for (@typeInfo(T).@"struct".field_names, 0..) |field_name, i| {
            if (std.mem.eql(u8, field_name, name)) {
                if (fields_seen[i]) return self.fail(key, "duplicate field `{s}`", .{name});
                fields_seen[i] = true;

                try self.path.append(self.scratch, .{ .field = field_name });
                defer _ = self.path.pop();
                return self.parseInto(self.document.node(pair.value), &@field(out, field_name));
            }
        }
        return self.fail(key, "unknown field `{s}`, {s}", .{ name, comptime expectedFields(T) });
    }

    fn parseUnion(self: *Parser, comptime T: type, node: *const c.yaml_node_t) ParseError!T {
        const info = @typeInfo(T).@"union";
        inline for (info.field_names, info.field_types) |name, Variant| {
            if (fits(Variant, node)) {
                var value: Variant = undefined;
                try self.parseInto(node, &value);
                return @unionInit(T, name, value);
            }
        }
        return self.failType(node, comptime expectedType(T));
    }

    fn failType(self: *Parser, node: *const c.yaml_node_t, expected: []const u8) ParseError {
        if (isNull(node)) return self.fail(node, "expected {s}, found null", .{expected});
        return switch (node.type) {
            c.YAML_SCALAR_NODE => self.fail(
                node,
                "expected {s}, found the string \"{f}\"",
                .{ expected, std.zig.fmtString(scalarText(node)) },
            ),
            c.YAML_SEQUENCE_NODE => self.fail(node, "expected {s}, found a sequence", .{expected}),
            c.YAML_MAPPING_NODE => self.fail(node, "expected {s}, found a mapping", .{expected}),
            else => unreachable,
        };
    }

    fn fail(
        self: *Parser,
        node: *const c.yaml_node_t,
        comptime fmt: []const u8,
        args: anytype,
    ) ParseError {
        try self.report(node, fmt, args);
        return error.InvalidYaml;
    }

    fn report(
        self: *Parser,
        node: *const c.yaml_node_t,
        comptime fmt: []const u8,
        args: anytype,
    ) Allocator.Error!void {
        try self.diagnostics.append(self.scratch, .{
            .line = node.start_mark.line,
            .column = node.start_mark.column,
            .path = try self.diagnostic_allocator.dupe(Diagnostic.PathSegment, self.path.items),
            .message = try std.fmt.allocPrint(self.diagnostic_allocator, fmt, args),
        });
    }
};

fn scalarText(node: *const c.yaml_node_t) []const u8 {
    const scalar = node.data.scalar;
    return scalar.value[0..scalar.length];
}

fn isNull(node: *const c.yaml_node_t) bool {
    if (node.type != c.YAML_SCALAR_NODE) return false;
    if (node.data.scalar.style != c.YAML_PLAIN_SCALAR_STYLE) return false;
    const text = scalarText(node);
    for ([_][]const u8{ "", "~", "null", "Null", "NULL" }) |spelling| {
        if (std.mem.eql(u8, text, spelling)) return true;
    }
    return false;
}

fn fits(comptime T: type, node: *const c.yaml_node_t) bool {
    if (T == []const u8) return node.type == c.YAML_SCALAR_NODE and !isNull(node);
    return switch (@typeInfo(T)) {
        .@"struct" => node.type == c.YAML_MAPPING_NODE,
        .pointer => node.type == c.YAML_SEQUENCE_NODE,
        else => @compileError("cannot pick a union variant of type " ++ @typeName(T)),
    };
}

fn expectedType(comptime T: type) []const u8 {
    if (T == []const u8) return "a string";
    return switch (@typeInfo(T)) {
        .@"struct" => "a mapping",
        .pointer => "a sequence",
        .optional => |info| expectedType(info.child),
        .@"union" => |info| {
            var text: []const u8 = "";
            for (info.field_types, 0..) |Variant, i| {
                if (i > 0) text = text ++ " or ";
                text = text ++ expectedType(Variant);
            }
            return text;
        },
        else => @compileError("cannot parse YAML into " ++ @typeName(T)),
    };
}

fn expectedFields(comptime T: type) []const u8 {
    const names = @typeInfo(T).@"struct".field_names;
    switch (names.len) {
        0 => return "there are no fields",
        1 => return "expected `" ++ names[0] ++ "`",
        2 => return "expected `" ++ names[0] ++ "` or `" ++ names[1] ++ "`",
        else => {
            var text: []const u8 = "expected one of `" ++ names[0] ++ "`";
            for (names[1..]) |name| text = text ++ ", `" ++ name ++ "`";
            return text;
        },
    }
}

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
    const actual = try fromSlice(T, std.testing.allocator, text);
    defer actual.deinit();
    try std.testing.expectEqualDeep(Result(T){ .value = expected }, actual.result);
}

fn expectDiagnostics(comptime T: type, expected: []const Diagnostic, text: []const u8) !void {
    const actual = try fromSlice(T, std.testing.allocator, text);
    defer actual.deinit();
    try std.testing.expectEqualDeep(Result(T){ .diagnostics = expected }, actual.result);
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
        .{ .message = "expected a mapping, found the string \"bad\"" },
    }, "bad");
}

test "reports every error" {
    try expectDiagnostics(TestRoot, &.{
        .{
            .line = 0,
            .column = 7,
            .path = &.{.{ .field = "title" }},
            .message = "expected a string, found a sequence",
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
            .message = "expected a field name, found a sequence",
        },
        .{
            .line = 4,
            .column = 6,
            .path = &.{.{ .field = "tags" }},
            .message = "expected a sequence, found null",
        },
        .{
            .line = 6,
            .column = 4,
            .path = &.{ .{ .field = "nodes" }, .{ .index = 0 } },
            .message = "expected a string or a mapping, found a sequence",
        },
        .{
            .line = 7,
            .column = 10,
            .path = &.{ .{ .field = "nodes" }, .{ .index = 1 }, .{ .field = "name" } },
            .message = "expected a string, found null",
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
    const parsed = try fromSlice(
        TestRoot,
        std.testing.allocator,
        "nodes: &a\n- {name: x, children: *a}\n- {name: y, children: *a}",
    );
    defer parsed.deinit();
    try std.testing.expectEqual(1, parsed.result.diagnostics.len);
    try std.testing.expectEqualStrings("nested too deeply", parsed.result.diagnostics[0].message);
}
