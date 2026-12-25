const std = @import("std");
const Allocator = std.mem.Allocator;
const c = @import("yaml_c");
const Diagnostic = @import("Diagnostic.zig");
const Document = @import("Document.zig");

pub const Error = Document.Error;

const max_depth = 128;

pub fn fromSliceLeaky(
    comptime T: type,
    allocator: Allocator,
    text: []const u8,
    diagnostics: *std.ArrayList(Diagnostic),
) Error!T {
    var diagnostic: Diagnostic = .{};
    var document = Document.init(text, &diagnostic) catch |err| switch (err) {
        error.InvalidYaml => {
            try diagnostics.append(allocator, diagnostic);
            return err;
        },
        error.OutOfMemory => return err,
    };
    defer document.deinit();

    const root = document.root() orelse {
        try diagnostics.append(allocator, .{ .message = "document is empty" });
        return error.InvalidYaml;
    };

    var parser: Parser = .{
        .allocator = allocator,
        .document = &document,
        .diagnostics = diagnostics,
    };
    var value: T = undefined;
    parser.parseInto(root, &value) catch |err| switch (err) {
        error.InvalidYaml, error.TooDeep => return error.InvalidYaml,
        error.OutOfMemory => return error.OutOfMemory,
    };
    return value;
}

const Parser = struct {
    allocator: Allocator,
    document: *Document,
    diagnostics: *std.ArrayList(Diagnostic),
    path: std.ArrayList(Diagnostic.PathSegment) = .empty,

    const ParseError = Error || error{TooDeep};

    fn parseInto(self: *Parser, node: *const c.yaml_node_t, out: anytype) ParseError!void {
        if (self.path.items.len > max_depth) {
            try self.report(node, "recursion limit exceeded", .{});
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
        return self.allocator.dupe(u8, scalarText(node));
    }

    fn parseSlice(self: *Parser, comptime T: type, node: *const c.yaml_node_t) ParseError![]const T {
        if (isNull(node) and scalarText(node).len == 0) return &.{};
        if (node.type != c.YAML_SEQUENCE_NODE) return self.failType(node, comptime expectedType([]const T));

        const items = node.data.sequence.items;
        const indexes = items.start[0 .. items.top - items.start];
        const slice = try self.allocator.alloc(T, indexes.len);
        var failed = false;
        for (indexes, slice, 0..) |index, *item, i| {
            try self.path.append(self.allocator, .{ .index = i });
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
        if (key.type != c.YAML_SCALAR_NODE) return self.failType(key, "field identifier");
        const name = scalarText(key);

        inline for (@typeInfo(T).@"struct".field_names, 0..) |field_name, i| {
            if (std.mem.eql(u8, field_name, name)) {
                if (fields_seen[i]) return self.fail(key, "duplicate field `{s}`", .{name});
                fields_seen[i] = true;

                try self.path.append(self.allocator, .{ .field = field_name });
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
        if (isNull(node)) return self.fail(node, "invalid type: unit value, expected {s}", .{expected});
        return switch (node.type) {
            c.YAML_SCALAR_NODE => self.fail(
                node,
                "invalid type: string \"{f}\", expected {s}",
                .{ std.zig.fmtString(scalarText(node)), expected },
            ),
            c.YAML_SEQUENCE_NODE => self.fail(node, "invalid type: sequence, expected {s}", .{expected}),
            c.YAML_MAPPING_NODE => self.fail(node, "invalid type: map, expected {s}", .{expected}),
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
        try self.diagnostics.append(self.allocator, .{
            .line = node.start_mark.line,
            .column = node.start_mark.column,
            .path = try self.allocator.dupe(Diagnostic.PathSegment, self.path.items),
            .message = try std.fmt.allocPrint(self.allocator, fmt, args),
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
        .@"struct" => "an object",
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
