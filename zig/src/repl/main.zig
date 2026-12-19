const std = @import("std");
const numen = @import("numen");

pub fn main() !void {
    var gpa: std.heap.DebugAllocator(.{}) = .init;
    defer _ = gpa.deinit();
    const allocator = gpa.allocator();

    var stdin_buffer: [4096]u8 = undefined;
    var stdout_buffer: [4096]u8 = undefined;

    var stdin_reader = std.fs.File.stdin().reader(&stdin_buffer);
    const stdin = &stdin_reader.interface;

    var stdout_writer = std.fs.File.stdout().writer(&stdout_buffer);
    const stdout = &stdout_writer.interface;

    try stdout.writeAll("numen-zig REPL (Phase 1)\n");
    try stdout.writeAll("> ");
    try stdout.flush();

    while (true) {
        const line = stdin.takeDelimiter('\n') catch |err| {
            if (err == error.EndOfStream) break;
            return err;
        } orelse break;

        const trimmed = std.mem.trim(u8, line, " \t\r");
        if (trimmed.len == 0) {
            try stdout.writeAll("> ");
            try stdout.flush();
            continue;
        }
        if (std.mem.eql(u8, trimmed, "quit") or std.mem.eql(u8, trimmed, "exit")) break;

        const result = numen.evaluate(allocator, trimmed, .{}) catch |err| {
            try stdout.print("Error: {s}\n> ", .{@errorName(err)});
            try stdout.flush();
            continue;
        };
        defer allocator.free(result);

        try stdout.print("= {s}\n> ", .{result});
        try stdout.flush();
    }
    try stdout.writeAll("\n");
    try stdout.flush();
}
