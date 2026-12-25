const std = @import("std");
const Stringify = std.json.Stringify;

pub fn write(comptime T: type, writer: *std.Io.Writer) Stringify.Error!void {
    var jw: Stringify = .{ .writer = writer, .options = .{ .whitespace = .indent_2 } };
    try jw.beginObject();
    try jw.objectField("$schema");
    try jw.write("https://json-schema.org/draft/2020-12/schema");
    try jw.objectField("title");
    try jw.write(comptime name(T));
    try writeStruct(&jw, T);

    const defs = comptime collect(T, &.{})[1..];
    if (defs.len > 0) {
        try jw.objectField("$defs");
        try jw.beginObject();
        inline for (defs) |D| {
            try jw.objectField(comptime name(D));
            try jw.beginObject();
            switch (@typeInfo(D)) {
                .@"struct" => try writeStruct(&jw, D),
                .@"union" => try writeUnion(&jw, D),
                else => unreachable,
            }
            try jw.endObject();
        }
        try jw.endObject();
    }
    try jw.endObject();
}

fn writeStruct(jw: *Stringify, comptime T: type) Stringify.Error!void {
    const info = @typeInfo(T).@"struct";
    try jw.objectField("type");
    try jw.write("object");
    try jw.objectField("properties");
    try jw.beginObject();
    inline for (info.field_names, info.field_types, info.field_attrs) |field_name, field_type, field_attrs| {
        try jw.objectField(field_name);
        try writeSchema(jw, field_type, field_attrs.defaultValue(field_type));
    }
    try jw.endObject();
    try jw.objectField("additionalProperties");
    try jw.write(false);
    const required = comptime requiredFields(T);
    if (required.len > 0) {
        try jw.objectField("required");
        try jw.write(required);
    }
}

fn writeUnion(jw: *Stringify, comptime T: type) Stringify.Error!void {
    try jw.objectField("anyOf");
    try jw.beginArray();
    inline for (@typeInfo(T).@"union".field_types) |Variant| try writeSchema(jw, Variant, null);
    try jw.endArray();
}

fn writeSchema(jw: *Stringify, comptime T: type, default: ?T) Stringify.Error!void {
    try jw.beginObject();
    switch (@typeInfo(T)) {
        .optional => |info| try writeKeywords(jw, info.child, true, null),
        else => try writeKeywords(jw, T, false, default),
    }
    try jw.endObject();
}

fn writeKeywords(jw: *Stringify, comptime T: type, comptime nullable: bool, default: ?T) Stringify.Error!void {
    if (T == []const u8) return writeType(jw, "string", nullable, default);
    switch (@typeInfo(T)) {
        .pointer => |info| {
            try writeType(jw, "array", nullable, default);
            try jw.objectField("items");
            try writeSchema(jw, info.child, null);
        },
        .@"struct", .@"union" => {
            if (nullable) @compileError("cannot write a schema for an optional " ++ @typeName(T));
            try jw.objectField("$ref");
            try jw.write("#/$defs/" ++ comptime name(T));
        },
        else => @compileError("cannot write a schema for " ++ @typeName(T)),
    }
}

fn writeType(jw: *Stringify, comptime type_name: []const u8, comptime nullable: bool, default: anytype) Stringify.Error!void {
    try jw.objectField("type");
    if (nullable) try jw.write(&[_][]const u8{ type_name, "null" }) else try jw.write(type_name);
    if (default) |value| {
        try jw.objectField("default");
        try jw.write(value);
    }
}

fn collect(comptime T: type, comptime seen: []const type) []const type {
    if (T == []const u8) return seen;
    return switch (@typeInfo(T)) {
        .optional => |info| collect(info.child, seen),
        .pointer => |info| collect(info.child, seen),
        .@"struct" => |info| if (contains(seen, T)) seen else blk: {
            var out: []const type = seen ++ &[_]type{T};
            for (info.field_types) |F| out = collect(F, out);
            break :blk out;
        },
        .@"union" => |info| if (contains(seen, T)) seen else blk: {
            var out: []const type = seen ++ &[_]type{T};
            for (info.field_types) |F| out = collect(F, out);
            break :blk out;
        },
        else => @compileError("cannot write a schema for " ++ @typeName(T)),
    };
}

fn contains(comptime types: []const type, comptime T: type) bool {
    for (types) |U| if (U == T) return true;
    return false;
}

fn requiredFields(comptime T: type) []const []const u8 {
    const info = @typeInfo(T).@"struct";
    var names: []const []const u8 = &.{};
    for (info.field_names, info.field_types, info.field_attrs) |field_name, field_type, field_attrs| {
        if (field_attrs.defaultValue(field_type) == null) names = names ++ &[_][]const u8{field_name};
    }
    return names;
}

fn name(comptime T: type) []const u8 {
    const full = @typeName(T);
    return full[if (std.mem.lastIndexOfScalar(u8, full, '.')) |i| i + 1 else 0..];
}
