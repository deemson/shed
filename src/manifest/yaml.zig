test {
    _ = @import("./yaml/model.zig");
    _ = @import("./yaml/parse.zig");
}

// test "accepts full manifest" {
//     var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
//     defer arena.deinit();
//     var diagnostic: Diagnostic = .{};
//
//     const actual = try parse(arena.allocator(),
//         \\path: manifest-path
//         \\shed: manifest-shed
//         \\include:
//         \\  - manifest1
//         \\  - manifest2
//         \\items:
//         \\  - item1-string
//         \\  - path: item2-path
//         \\    shed: item2-shed
//         \\    items:
//         \\      - item2-string-item
//         \\      - path: item2-object-item-path
//         \\        shed: item2-object-item-shed
//         \\  - path: item3-path
//         \\
//     , &diagnostic);
//
//     const expected: Manifest = .{
//         .path = "manifest-path",
//         .shed = "manifest-shed",
//         .include = &.{ "manifest1", "manifest2" },
//         .items = &.{
//             .{ .path = "item1-string" },
//             .{ .item = .{
//                 .path = "item2-path",
//                 .shed = "item2-shed",
//                 .items = &.{
//                     .{ .path = "item2-string-item" },
//                     .{ .item = .{
//                         .path = "item2-object-item-path",
//                         .shed = "item2-object-item-shed",
//                     } },
//                 },
//             } },
//             .{ .item = .{ .path = "item3-path" } },
//         },
//     };
//
//     try std.testing.expectEqualDeep(expected, actual);
// }
