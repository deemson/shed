const std = @import("std");
const c = @import("yaml_c");

const model = @import("model.zig");

pub const Diagnostic = struct {
    line: usize = 0,
    column: usize = 0,
};

pub fn parse(arena: std.mem.Allocator, text: []const u8, diagnostics: *std.ArrayList(Diagnostic)) !model.Manifest {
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

    const temp_pairs = root_node.*.data.mapping.pairs;
    const root_node_pairs: []const c.yaml_node_pair_t = temp_pairs.start[0 .. temp_pairs.top - temp_pairs.start];
    for (root_node_pairs) |pair| {
        _ = pair;
    }

    return .{};
}

test "rejects empty yaml" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var diagnostics: std.ArrayList(Diagnostic) = .empty;

    try std.testing.expectError(error.InvalidYaml, parse(arena.allocator(), "", &diagnostics));
}

test "rejects bad yaml" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var diagnostics: std.ArrayList(Diagnostic) = .empty;

    try std.testing.expectError(error.InvalidYaml, parse(arena.allocator(), "[", &diagnostics));
    try std.testing.expectEqualDeep(&[_]Diagnostic{.{ .line = 1, .column = 0 }}, diagnostics.items);
}

test "rejects non-object root" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var diagnostics: std.ArrayList(Diagnostic) = .empty;

    try std.testing.expectError(error.InvalidYaml, parse(arena.allocator(), "bad", &diagnostics));
    try std.testing.expectEqualDeep(&[_]Diagnostic{.{ .line = 0, .column = 0 }}, diagnostics.items);
}

test "accepts empty manifest" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var diagnostics: std.ArrayList(Diagnostic) = .empty;

    const actual = try parse(arena.allocator(), "{}", &diagnostics);
    try std.testing.expectEqualDeep(model.Manifest{}, actual);
}
