const std = @import("std");
const numen = @import("numen");

/// Run a corpus file: each non-comment line is `expression => expected`.
/// Returns the number of passed/failed tests.
pub fn runCorpus(allocator: std.mem.Allocator, corpus_path: []const u8) !CorpusResult {
    const file = try std.fs.cwd().openFile(corpus_path, .{});
    defer file.close();

    const content = try file.readToEndAlloc(allocator, 10 * 1024 * 1024);
    defer allocator.free(content);

    var result = CorpusResult{};
    var lines = std.mem.splitScalar(u8, content, '\n');

    while (lines.next()) |line| {
        const trimmed = std.mem.trim(u8, line, " \t\r");
        if (trimmed.len == 0) continue;
        if (trimmed[0] == '#') continue;

        // Find the => separator
        const arrow = std.mem.indexOf(u8, trimmed, "=>") orelse continue;
        const expr = std.mem.trim(u8, trimmed[0..arrow], " \t");
        var expected = std.mem.trim(u8, trimmed[arrow + 2 ..], " \t");

        if (expr.len == 0 or expected.len == 0) continue;

        result.total += 1;

        // Check if expected is an error expectation (!error ...)
        const expects_error = std.mem.startsWith(u8, expected, "!error");
        if (expects_error) {
            expected = std.mem.trim(u8, expected["!error".len..], " ");
        }

        const actual = numen.evaluate(allocator, expr, .{ .now = 1768694400 }) catch |err| {
            // We got an error
            if (expects_error) {
                // Error was expected — this is a pass
                result.passed += 1;
            } else {
                result.failed += 1;
                const owned_expr = try allocator.dupe(u8, expr);
                const owned_expected = try allocator.dupe(u8, expected);
                const owned_actual = try std.fmt.allocPrint(allocator, "ERROR: {s}", .{@errorName(err)});
                result.failures.append(allocator, .{
                    .expr = owned_expr,
                    .expected = owned_expected,
                    .actual = owned_actual,
                }) catch {
                    allocator.free(owned_expr);
                    allocator.free(owned_expected);
                    allocator.free(owned_actual);
                };
            }
            continue;
        };
        defer allocator.free(actual);

        // We got a result
        if (expects_error) {
            // Error was expected but we got a result — failure
            result.failed += 1;
            const owned_expr = try allocator.dupe(u8, expr);
            const owned_expected = try allocator.dupe(u8, expected);
            const owned_actual = try allocator.dupe(u8, actual);
            result.failures.append(allocator, .{
                .expr = owned_expr,
                .expected = owned_expected,
                .actual = owned_actual,
            }) catch {
                allocator.free(owned_expr);
                allocator.free(owned_expected);
                allocator.free(owned_actual);
            };
            continue;
        }

        if (std.mem.eql(u8, actual, expected)) {
            result.passed += 1;
        } else {
            result.failed += 1;
            const owned_expr = try allocator.dupe(u8, expr);
            const owned_expected = try allocator.dupe(u8, expected);
            const owned_actual = try allocator.dupe(u8, actual);
            result.failures.append(allocator, .{
                .expr = owned_expr,
                .expected = owned_expected,
                .actual = owned_actual,
            }) catch {
                allocator.free(owned_expr);
                allocator.free(owned_expected);
                allocator.free(owned_actual);
            };
        }
    }

    return result;
}

pub const Failure = struct {
    expr: []const u8,
    expected: []const u8,
    actual: []const u8,
};

pub const CorpusResult = struct {
    total: usize = 0,
    passed: usize = 0,
    failed: usize = 0,
    failures: std.ArrayList(Failure) = .empty,

    pub fn deinit(self: *CorpusResult, allocator: std.mem.Allocator) void {
        for (self.failures.items) |f| {
            allocator.free(f.expr);
            allocator.free(f.expected);
            allocator.free(f.actual);
        }
        self.failures.deinit(allocator);
    }
};

fn runAndReport(allocator: std.mem.Allocator, name: []const u8, path: []const u8) !void {
    var result = try runCorpus(allocator, path);
    defer result.deinit(allocator);

    std.debug.print("\n{s}: {d}/{d} passed\n", .{ name, result.passed, result.total });
    for (result.failures.items) |f| {
        std.debug.print("  FAIL: {s} => expected '{s}', got '{s}'\n", .{ f.expr, f.expected, f.actual });
    }
}

test "corpus: arithmetic" {
    try runAndReport(std.testing.allocator, "arithmetic.corpus", "tests/corpus/arithmetic.corpus");
}

test "corpus: compare" {
    try runAndReport(std.testing.allocator, "compare.corpus", "tests/corpus/compare.corpus");
}

test "corpus: logic" {
    try runAndReport(std.testing.allocator, "logic.corpus", "tests/corpus/logic.corpus");
}

test "corpus: functions" {
    try runAndReport(std.testing.allocator, "functions.corpus", "tests/corpus/functions.corpus");
}

test "corpus: units" {
    try runAndReport(std.testing.allocator, "units.corpus", "tests/corpus/units.corpus");
}

test "corpus: datetime" {
    try runAndReport(std.testing.allocator, "datetime.corpus", "tests/corpus/datetime.corpus");
}

test "corpus: duration" {
    try runAndReport(std.testing.allocator, "duration.corpus", "tests/corpus/duration.corpus");
}

test "corpus: ambiguity" {
    try runAndReport(std.testing.allocator, "ambiguity.corpus", "tests/corpus/ambiguity.corpus");
}

test "corpus: errors" {
    try runAndReport(std.testing.allocator, "errors.corpus", "tests/corpus/errors.corpus");
}

test "corpus: fault-tolerance" {
    try runAndReport(std.testing.allocator, "fault-tolerance.corpus", "tests/corpus/fault-tolerance.corpus");
}

test "corpus: nlp" {
    try runAndReport(std.testing.allocator, "nlp.corpus", "tests/corpus/nlp.corpus");
}

test "corpus: prime" {
    try runAndReport(std.testing.allocator, "prime.corpus", "tests/corpus/prime.corpus");
}

test "corpus: strings" {
    try runAndReport(std.testing.allocator, "strings.corpus", "tests/corpus/strings.corpus");
}
