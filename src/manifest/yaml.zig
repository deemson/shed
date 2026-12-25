const std = @import("std");
const yaml = @import("../yaml.zig");
const Diagnostic = @import("../yaml.zig").Diagnostic;

pub const Manifest = @import("yaml/model.zig").Manifest;
pub const Item = @import("yaml/model.zig").Item;
pub const ItemKind = @import("yaml/model.zig").ItemKind;
pub const load = @import("yaml/load.zig").load;

pub fn writeSchema(writer: *std.Io.Writer) std.json.Stringify.Error!void {
    return yaml.writeSchema(Manifest, writer);
}

fn expectManifest(expected: Manifest, text: []const u8) !void {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    var diagnostics: std.ArrayList(Diagnostic) = .empty;

    const actual = try load(arena.allocator(), text, &diagnostics);
    try std.testing.expectEqualDeep(expected, actual);
}

fn expectError(expected: []const u8, text: []const u8) !void {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    var diagnostics: std.ArrayList(Diagnostic) = .empty;

    try std.testing.expectError(error.InvalidYaml, load(arena.allocator(), text, &diagnostics));
    try std.testing.expectEqual(1, diagnostics.items.len);
    try std.testing.expectEqualStrings(expected, diagnostics.items[0].message);
}

test "accepts full manifest" {
    try expectManifest(.{
        .path = "manifest-path",
        .shed = "manifest-shed",
        .include = &.{ "manifest1", "manifest2" },
        .items = &.{
            .{ .path = "item1-string" },
            .{ .item = .{
                .path = "item2-path",
                .shed = "item2-shed",
                .items = &.{
                    .{ .path = "item2-string-item" },
                    .{ .item = .{
                        .path = "item2-object-item-path",
                        .shed = "item2-object-item-shed",
                    } },
                },
            } },
            .{ .item = .{ .path = "item3-path" } },
        },
    },
        \\path: manifest-path
        \\shed: manifest-shed
        \\include:
        \\  - manifest1
        \\  - manifest2
        \\items:
        \\  - item1-string
        \\  - path: item2-path
        \\    shed: item2-shed
        \\    items:
        \\      - item2-string-item
        \\      - path: item2-object-item-path
        \\        shed: item2-object-item-shed
        \\  - path: item3-path
        \\
    );
}

test "rejects non-object manifest" {
    try expectError("expected a mapping, found the string \"bad\"", "bad");
}

test "rejects unknown fields" {
    try expectError(
        "unknown field `bad`, expected one of `path`, `shed`, `include`, `items`",
        "bad: value",
    );
}

test "accepts empty manifest" {
    try expectManifest(.{}, "{}");
}

test "accepts bare string root items" {
    try expectManifest(
        .{ .items = &.{.{ .path = "bare-string" }} },
        \\items:
        \\  - bare-string
        \\
        ,
    );
}

test "writes the schema" {
    var out: std.Io.Writer.Allocating = .init(std.testing.allocator);
    defer out.deinit();

    try writeSchema(&out.writer);
    try std.testing.expectEqualStrings(
        \\{
        \\  "$schema": "https://json-schema.org/draft/2020-12/schema",
        \\  "title": "Manifest",
        \\  "type": "object",
        \\  "properties": {
        \\    "path": {
        \\      "type": [
        \\        "string",
        \\        "null"
        \\      ]
        \\    },
        \\    "shed": {
        \\      "type": [
        \\        "string",
        \\        "null"
        \\      ]
        \\    },
        \\    "include": {
        \\      "type": "array",
        \\      "default": [],
        \\      "items": {
        \\        "type": "string"
        \\      }
        \\    },
        \\    "items": {
        \\      "type": "array",
        \\      "default": [],
        \\      "items": {
        \\        "$ref": "#/$defs/ItemKind"
        \\      }
        \\    }
        \\  },
        \\  "additionalProperties": false,
        \\  "$defs": {
        \\    "ItemKind": {
        \\      "anyOf": [
        \\        {
        \\          "type": "string"
        \\        },
        \\        {
        \\          "$ref": "#/$defs/Item"
        \\        }
        \\      ]
        \\    },
        \\    "Item": {
        \\      "type": "object",
        \\      "properties": {
        \\        "path": {
        \\          "type": "string"
        \\        },
        \\        "shed": {
        \\          "type": [
        \\            "string",
        \\            "null"
        \\          ]
        \\        },
        \\        "items": {
        \\          "type": [
        \\            "array",
        \\            "null"
        \\          ],
        \\          "items": {
        \\            "$ref": "#/$defs/ItemKind"
        \\          }
        \\        }
        \\      },
        \\      "additionalProperties": false,
        \\      "required": [
        \\        "path"
        \\      ]
        \\    }
        \\  }
        \\}
    , out.written());
}
