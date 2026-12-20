const std = @import("std");

pub const value = @import("value.zig");
pub const lexer = @import("lexer.zig");
pub const ast = @import("ast.zig");
pub const parser = @import("parser.zig");
pub const interpreter = @import("interpreter.zig");
pub const functions = @import("functions.zig");
pub const unit = @import("unit.zig");
pub const builtin_units = @import("builtin_units.zig");
pub const datetime = @import("datetime.zig");
pub const timezone = @import("timezone.zig");
pub const locale = @import("locale.zig");
pub const exact_render = @import("exact_render.zig");

pub const Number = value.Number;
pub const Value = value.Value;
pub const NumberOutputFormat = value.NumberOutputFormat;
pub const UnitDatabase = unit.UnitDatabase;
pub const UnitDef = unit.UnitDef;
pub const CompoundUnit = unit.CompoundUnit;
pub const Dimension = unit.Dimension;
pub const Duration = datetime.Duration;
pub const DateTime = datetime.DateTime;
pub const Timezone = timezone.Timezone;

pub const EvalOptions = struct {
    now: ?i64 = null,
    strict: bool = false,
};

pub const EvalError = interpreter.EvalError || parser.ParseError || std.mem.Allocator.Error;

/// Evaluate an expression and return the result as a string.
pub fn evaluate(allocator: std.mem.Allocator, expr: []const u8, opts: EvalOptions) EvalError![]u8 {
    var db = UnitDatabase.init(allocator);
    defer db.deinit();

    var p: parser.Parser = undefined;
    p.initWithUnits(allocator, expr, &db);
    if (opts.now) |n| p.setNow(n);
    defer p.deinit();

    const root = try p.parse();
    var result = try interpreter.eval(p.arena.allocator(), root, &db);
    // Implicit unit conversion: convert units with implicit_target (e.g. rem → px)
    if (result == .number and result.number.unit != null and !result.number.explicitly_converted) {
        if (result.number.unit.?.sole()) |sole_def| {
            if (sole_def.implicit_target.len > 0) {
                if (db.findUnit(sole_def.implicit_target)) |target_def| {
                    if (target_def) |td| {
                        const converted = db.convert(result.number.value, sole_def, td) catch result.number.value;
                        const terms = try db.allocator().alloc(unit.UnitTerm, 1);
                        terms[0] = .{ .def = td };
                        result.number.unit = .{ .terms = terms };
                        result.number.value = converted;
                        result.number.raw_unit = td.id;
                    }
                } else |_| {}
            }
        }
    }
    return result.toString(allocator);
}

/// Evaluate an expression and return the structured result.
pub fn compute(allocator: std.mem.Allocator, expr: []const u8, opts: EvalOptions) EvalError!Value {
    var db = UnitDatabase.init(allocator);
    defer db.deinit();

    var p: parser.Parser = undefined;
    p.initWithUnits(allocator, expr, &db);
    if (opts.now) |n| p.setNow(n);
    defer p.deinit();

    const root = try p.parse();
    return interpreter.eval(p.arena.allocator(), root, &db);
}

// Tests
test "basic arithmetic" {
    const allocator = std.testing.allocator;

    const result = try evaluate(allocator, "1 + 2", .{});
    defer allocator.free(result);
    try std.testing.expectEqualStrings("3", result);
}

test "multiplication and division" {
    const allocator = std.testing.allocator;

    const result = try evaluate(allocator, "10 * 2 + 6 / 3", .{});
    defer allocator.free(result);
    try std.testing.expectEqualStrings("22", result);
}

test "parentheses" {
    const allocator = std.testing.allocator;

    const result = try evaluate(allocator, "(1 + 2) * 3", .{});
    defer allocator.free(result);
    try std.testing.expectEqualStrings("9", result);
}

test "exponentiation" {
    const allocator = std.testing.allocator;

    const result = try evaluate(allocator, "2 ^ 10", .{});
    defer allocator.free(result);
    try std.testing.expectEqualStrings("1,024", result);
}

test "unary minus" {
    const allocator = std.testing.allocator;

    const result = try evaluate(allocator, "-5 + 3", .{});
    defer allocator.free(result);
    try std.testing.expectEqualStrings("-2", result);
}

test "comparison operators" {
    const allocator = std.testing.allocator;

    const result = try evaluate(allocator, "5 > 3", .{});
    defer allocator.free(result);
    try std.testing.expectEqualStrings("true", result);
}

test "logical operators" {
    const allocator = std.testing.allocator;

    const result = try evaluate(allocator, "true && false", .{});
    defer allocator.free(result);
    try std.testing.expectEqualStrings("false", result);
}

test "boolean literals" {
    const allocator = std.testing.allocator;

    const result = try evaluate(allocator, "true", .{});
    defer allocator.free(result);
    try std.testing.expectEqualStrings("true", result);
}

test "math functions" {
    const allocator = std.testing.allocator;

    const result = try evaluate(allocator, "sqrt(16)", .{});
    defer allocator.free(result);
    try std.testing.expectEqualStrings("4", result);
}

test "float arithmetic" {
    const allocator = std.testing.allocator;

    const result = try evaluate(allocator, "1.5 + 2.25", .{});
    defer allocator.free(result);
    try std.testing.expectEqualStrings("3.75", result);
}

test "modulo" {
    const allocator = std.testing.allocator;

    const result = try evaluate(allocator, "10 % 3", .{});
    defer allocator.free(result);
    try std.testing.expectEqualStrings("1", result);
}

test "bitwise operators" {
    const allocator = std.testing.allocator;

    const result = try evaluate(allocator, "5 & 3", .{});
    defer allocator.free(result);
    try std.testing.expectEqualStrings("1", result);
}

test "hexadecimal literal" {
    const allocator = std.testing.allocator;

    const result = try evaluate(allocator, "0xFF", .{});
    defer allocator.free(result);
    try std.testing.expectEqualStrings("255", result);
}

test "scientific notation" {
    const allocator = std.testing.allocator;

    const result = try evaluate(allocator, "1e3", .{});
    defer allocator.free(result);
    try std.testing.expectEqualStrings("1,000", result);
}

// Unit system tests
test "unit database initialization" {
    const allocator = std.testing.allocator;
    var db = unit.UnitDatabase.init(allocator);
    defer db.deinit();

    const meter = try db.findUnit("meter");
    try std.testing.expect(meter != null);
    try std.testing.expectEqualStrings("meter", meter.?.id);
}

test "unit lookup by alias" {
    const allocator = std.testing.allocator;
    var db = unit.UnitDatabase.init(allocator);
    defer db.deinit();

    const m = try db.findUnit("m");
    try std.testing.expect(m != null);
    try std.testing.expectEqualStrings("meter", m.?.id);
}

test "prefixed unit expansion" {
    const allocator = std.testing.allocator;
    var db = unit.UnitDatabase.init(allocator);
    defer db.deinit();

    const km = try db.findUnit("km");
    try std.testing.expect(km != null);
    try std.testing.expectEqual(@as(f64, 1000), km.?.factor);
}

test "unit conversion" {
    const allocator = std.testing.allocator;
    var db = unit.UnitDatabase.init(allocator);
    defer db.deinit();

    const meter = (try db.findUnit("meter")).?;
    const foot = (try db.findUnit("foot")).?;

    const result = try db.convert(1.0, meter, foot);
    try std.testing.expectApproxEqAbs(@as(f64, 3.28084), result, 0.0001);
}

test "temperature conversion with offset" {
    const allocator = std.testing.allocator;
    var db = unit.UnitDatabase.init(allocator);
    defer db.deinit();

    const celsius = (try db.findUnit("celsius")).?;
    const fahrenheit = (try db.findUnit("fahrenheit")).?;

    const result = try db.convert(0.0, celsius, fahrenheit);
    try std.testing.expectApproxEqAbs(@as(f64, 32.0), result, 0.001);
}

test "compound unit dimension" {
    const allocator = std.testing.allocator;
    var db = unit.UnitDatabase.init(allocator);
    defer db.deinit();

    const compounds = try db.findCompounds("kmh");
    try std.testing.expect(compounds.items.len > 0);

    const dim = compounds.items[0].dimension();
    try std.testing.expectEqual(@as(i8, 1), dim.length);
    try std.testing.expectEqual(@as(i8, -1), dim.time);
}

test "dimension traits" {
    const length_traits = unit.traitsOf(unit.dimensions.LENGTH);
    try std.testing.expectEqual(@as(i8, 1), length_traits.signature.length);

    const speed_traits = unit.traitsOf(unit.dimensions.SPEED);
    try std.testing.expectEqual(@as(i8, 1), speed_traits.signature.length);
    try std.testing.expectEqual(@as(i8, -1), speed_traits.signature.time);
}

// Expression-level unit tests
test "evaluate with unit: 5 km" {
    const allocator = std.testing.allocator;

    const result = try evaluate(allocator, "5 km", .{});
    defer allocator.free(result);
    try std.testing.expectEqualStrings("5km", result);
}

test "unit conversion: 1 m to ft" {
    const allocator = std.testing.allocator;

    const result = try evaluate(allocator, "1 m to ft", .{});
    defer allocator.free(result);
    // 1 meter = 3.28084 feet
    try std.testing.expect(std.mem.startsWith(u8, result, "3.28"));
}

test "temperature conversion: 0 celsius to fahrenheit" {
    const allocator = std.testing.allocator;

    const result = try evaluate(allocator, "0 celsius to fahrenheit", .{});
    defer allocator.free(result);
    try std.testing.expectEqualStrings("32°F", result);
}

test "add with same unit: 1 km + 2 km" {
    const allocator = std.testing.allocator;

    const result = try evaluate(allocator, "1 km + 2 km", .{});
    defer allocator.free(result);
    try std.testing.expectEqualStrings("3km", result);
}

// Datetime/Duration expression tests
test "datetime literal" {
    const allocator = std.testing.allocator;

    const result = try evaluate(allocator, "2024-01-15T10:30:00Z", .{});
    defer allocator.free(result);
    try std.testing.expectEqualStrings("2024-01-15 10:30:00 (Etc/UTC)", result);
}

test "date literal" {
    const allocator = std.testing.allocator;

    const result = try evaluate(allocator, "2024-01-15", .{});
    defer allocator.free(result);
    try std.testing.expectEqualStrings("2024-01-15 00:00:00 (Etc/UTC)", result);
}

test "duration: 5 days" {
    const allocator = std.testing.allocator;

    const result = try evaluate(allocator, "5 days", .{});
    defer allocator.free(result);
    try std.testing.expectEqualStrings("5d", result);
}

test "duration: 2 hours" {
    const allocator = std.testing.allocator;

    const result = try evaluate(allocator, "2 hours", .{});
    defer allocator.free(result);
    try std.testing.expectEqualStrings("2h", result);
}

// Natural language feature tests
test "today keyword" {
    const allocator = std.testing.allocator;

    const result = try evaluate(allocator, "today", .{});
    defer allocator.free(result);
    // Should be a date at midnight UTC
    try std.testing.expect(std.mem.endsWith(u8, result, " 00:00:00 (Etc/UTC)"));
}

test "yesterday keyword" {
    const allocator = std.testing.allocator;

    const result = try evaluate(allocator, "yesterday", .{});
    defer allocator.free(result);
    try std.testing.expect(std.mem.endsWith(u8, result, " 00:00:00 (Etc/UTC)"));
}

test "tomorrow keyword" {
    const allocator = std.testing.allocator;

    const result = try evaluate(allocator, "tomorrow", .{});
    defer allocator.free(result);
    try std.testing.expect(std.mem.endsWith(u8, result, " 00:00:00 (Etc/UTC)"));
}
