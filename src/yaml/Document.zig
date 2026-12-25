const Document = @This();

const std = @import("std");
const c = @import("yaml_c");
const Diagnostic = @import("Diagnostic.zig");

value: c.yaml_document_t,

pub const Error = error{ OutOfMemory, InvalidYaml };

pub fn init(text: []const u8, diagnostic: *Diagnostic) Error!Document {
    var parser: c.yaml_parser_t = undefined;
    if (c.yaml_parser_initialize(&parser) == 0) return error.OutOfMemory;
    defer c.yaml_parser_delete(&parser);
    c.yaml_parser_set_input_string(&parser, text.ptr, text.len);

    var self: Document = undefined;
    if (c.yaml_parser_load(&parser, &self.value) == 0) {
        if (parser.@"error" == c.YAML_MEMORY_ERROR) return error.OutOfMemory;
        diagnostic.* = .{
            .line = parser.problem_mark.line,
            .column = parser.problem_mark.column,
            .message = std.mem.span(parser.problem),
        };
        return error.InvalidYaml;
    }
    return self;
}

pub fn deinit(self: *Document) void {
    c.yaml_document_delete(&self.value);
}

pub fn root(self: *Document) ?*c.yaml_node_t {
    return c.yaml_document_get_root_node(&self.value);
}

pub fn node(self: *Document, index: c_int) *c.yaml_node_t {
    return c.yaml_document_get_node(&self.value, index);
}
