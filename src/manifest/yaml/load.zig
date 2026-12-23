const std = @import("std");
const c = @import("yaml_c");
const model = @import("model.zig");

pub const Diagnostic = struct {
    line: usize = 0,
    column: usize = 0,
    path: []const Segment = &.{},

    pub const Segment = union(enum) {
        field: []const u8,
        index: usize,
    };
};

const State = struct {
    arena: std.mem.Allocator,
    document: *c.yaml_document_t,
    diagnostics: *std.ArrayList(Diagnostic),
    path: std.ArrayList(Diagnostic.Segment) = .empty,

    fn scalarText(self: *State, node: *c.yaml_node_t) ![]const u8 {
        if (node.type != c.YAML_SCALAR_NODE) return self.fail(node);
        return node.data.scalar.value[0..node.data.scalar.length];
    }

    fn mappingPairs(self: *State, n: *c.yaml_node_t) ![]const c.yaml_node_pair_t {
        if (n.type != c.YAML_MAPPING_NODE) return self.fail(n);
        const pairs = n.data.mapping.pairs;
        return pairs.start[0 .. pairs.top - pairs.start];
    }

    fn fail(self: *State, node: *c.yaml_node_t) error{ OutOfMemory, InvalidYaml } {
        try self.diagnostics.append(self.arena, .{
            .line = node.start_mark.line,
            .column = node.start_mark.column,
            .path = try self.arena.dupe(Diagnostic.Segment, self.path.items),
        });
        return error.InvalidYaml;
    }
};

pub fn load(arena: std.mem.Allocator, text: []const u8, diagnostics: *std.ArrayList(Diagnostic)) !model.Manifest {
    var parser: c.yaml_parser_t = undefined;

    if (c.yaml_parser_initialize(&parser) == 0) {
        return error.OutOfMemory;
    }
    defer c.yaml_parser_delete(&parser);

    c.yaml_parser_set_input_string(&parser, text.ptr, text.len);

    var document: c.yaml_document_t = undefined;
    if (c.yaml_parser_load(&parser, &document) == 0) {
        try diagnostics.append(arena, .{
            .line = parser.problem_mark.line,
            .column = parser.problem_mark.column,
        });
        return error.InvalidYaml;
    }
    defer c.yaml_document_delete(&document);

    const root_node = c.yaml_document_get_root_node(&document);
    if (root_node == null) {
        return error.InvalidYaml;
    }
    if (root_node.*.type != c.YAML_MAPPING_NODE) {
        try diagnostics.append(arena, .{
            .line = root_node.*.start_mark.line,
            .column = root_node.*.start_mark.column,
        });
        return error.InvalidYaml;
    }

    // const state = State{ .arena = arena, .document = document, .diagnostics = diagnostics };

    return .{};
}

test "rejects empty yaml" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var diagnostics: std.ArrayList(Diagnostic) = .empty;

    try std.testing.expectError(error.InvalidYaml, load(arena.allocator(), "", &diagnostics));
}

test "rejects bad yaml" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var diagnostics: std.ArrayList(Diagnostic) = .empty;

    try std.testing.expectError(error.InvalidYaml, load(arena.allocator(), "[", &diagnostics));
    try std.testing.expectEqualDeep(&[_]Diagnostic{.{ .line = 1, .column = 0 }}, diagnostics.items);
}

test "rejects non-object root" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var diagnostics: std.ArrayList(Diagnostic) = .empty;

    try std.testing.expectError(error.InvalidYaml, load(arena.allocator(), "bad", &diagnostics));
    try std.testing.expectEqualDeep(&[_]Diagnostic{.{ .line = 0, .column = 0 }}, diagnostics.items);
}

test "accepts empty manifest" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var diagnostics: std.ArrayList(Diagnostic) = .empty;

    const actual = try load(arena.allocator(), "{}", &diagnostics);
    try std.testing.expectEqualDeep(model.Manifest{}, actual);
}
