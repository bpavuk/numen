const std = @import("std");
const value = @import("value.zig");
const ast = @import("ast.zig");
const functions = @import("functions.zig");
const unit_mod = @import("unit.zig");
const datetime_mod = @import("datetime.zig");
const timezone_mod = @import("timezone.zig");

const Value = value.Value;
const Number = value.Number;
const Expr = ast.Expr;

pub const EvalError = error{
    DivisionByZero,
    ModuloByZero,
    ShiftOutOfRange,
    TypeMismatch,
    UnknownFunction,
    InvalidArgumentCount,
    InvalidArgumentType,
    UnknownUnit,
    DimensionMismatch,
    NoCurrencyProvider,
    OutOfMemory,
};

pub fn eval(allocator: std.mem.Allocator, expr: *const Expr, unit_db: ?*unit_mod.UnitDatabase) EvalError!Value {
    return switch (expr.*) {
        .number => |n| .{ .number = n },
        .string => |s| .{ .string = s },
        .boolean => |b| .{ .boolean = b },
        .datetime => |dt| .{ .datetime = dt },
        .duration => |d| .{ .duration = d },
        .paren => |inner| eval(allocator, inner, unit_db),
        .unary => |u| evalUnary(allocator, u, unit_db),
        .binary => |b| evalBinary(allocator, b, unit_db),
        .function_call => |fc| evalFunctionCall(allocator, fc, unit_db),
        .unit => |u| evalUnit(allocator, u, unit_db),
        .conversion => |c| evalConversion(allocator, c, unit_db),
        .percent => |p| evalPercent(allocator, p, unit_db),
        .format_conversion => |fc| evalFormatConversion(allocator, fc, unit_db),
    };
}

fn evalFormatConversion(allocator: std.mem.Allocator, fc: Expr.FormatConversionExpr, unit_db: ?*unit_mod.UnitDatabase) EvalError!Value {
    const v = try eval(allocator, fc.expr, unit_db);
    if (v != .number) return error.TypeMismatch;

    const fmt = fc.format;
    const output_format: value.NumberOutputFormat = if (std.mem.eql(u8, fmt, "hex") or std.mem.eql(u8, fmt, "hexadecimal"))
        .hexadecimal
    else if (std.mem.eql(u8, fmt, "binary"))
        .binary
    else if (std.mem.eql(u8, fmt, "octal"))
        .octal
    else
        .decimal;

    // Render the number in the target format and return as a string
    const rendered = try v.number.render(allocator, output_format);
    return .{ .string = rendered };
}

fn evalPercent(allocator: std.mem.Allocator, inner: *const Expr, unit_db: ?*unit_mod.UnitDatabase) EvalError!Value {
    const v = try eval(allocator, inner, unit_db);
    if (v != .number) return error.TypeMismatch;
    var result = v.number;
    result.value = result.value / 100.0;
    result.is_percentage = true;
    return .{ .number = result };
}

fn evalUnary(allocator: std.mem.Allocator, u: Expr.Unary, unit_db: ?*unit_mod.UnitDatabase) EvalError!Value {
    const operand = try eval(allocator, u.operand, unit_db);

    if (std.mem.eql(u8, u.op, "-")) {
        return switch (operand) {
            .number => |n| .{ .number = n.neg() },
            else => error.TypeMismatch,
        };
    }
    if (std.mem.eql(u8, u.op, "!")) {
        return switch (operand) {
            .boolean => |b| .{ .boolean = !b },
            else => error.TypeMismatch,
        };
    }
    return error.TypeMismatch;
}

fn evalBinary(allocator: std.mem.Allocator, b: Expr.Binary, unit_db: ?*unit_mod.UnitDatabase) EvalError!Value {
    const lhs = try eval(allocator, b.lhs, unit_db);
    const rhs = try eval(allocator, b.rhs, unit_db);
    const op = b.op;

    // Helper: convert a number with duration unit to Duration
    const numberToDuration = struct {
        fn convert(n: Number, db: *unit_mod.UnitDatabase) ?datetime_mod.Duration {
            _ = db;
            if (n.unit == null) return null;
            const compound = n.unit.?;
            const sole = compound.sole() orelse return null;
            if (!std.mem.eql(u8, sole.dimension, unit_mod.dimensions.DURATION)) return null;
            const total_secs = n.value * sole.factor;
            var dur = datetime_mod.Duration.fromSeconds(@intFromFloat(total_secs));
            const frac = total_secs - @as(f64, @floatFromInt(@as(i64, @intFromFloat(total_secs))));
            if (frac != 0) dur.nanoseconds = @intFromFloat(frac * 1_000_000_000);
            if (std.mem.eql(u8, sole.id, "year") or std.mem.eql(u8, sole.id, "yr")) {
                dur = datetime_mod.Duration{ .years = @intFromFloat(n.value) };
            } else if (std.mem.eql(u8, sole.id, "month") or std.mem.eql(u8, sole.id, "mo")) {
                dur = datetime_mod.Duration{ .months = @intFromFloat(n.value) };
            }
            return dur;
        }
    }.convert;

    // Datetime + duration, datetime - duration
    if (lhs == .datetime and rhs == .duration) {
        if (std.mem.eql(u8, op, "+")) return .{ .datetime = lhs.datetime.addDuration(rhs.duration) };
        if (std.mem.eql(u8, op, "-")) return .{ .datetime = lhs.datetime.subDuration(rhs.duration) };
    }
    if (lhs == .datetime and rhs == .number and unit_db != null) {
        if (numberToDuration(rhs.number, unit_db.?)) |dur| {
            if (std.mem.eql(u8, op, "+")) return .{ .datetime = lhs.datetime.addDuration(dur) };
            if (std.mem.eql(u8, op, "-")) return .{ .datetime = lhs.datetime.subDuration(dur) };
        }
    }
    if (lhs == .number and unit_db != null and rhs == .datetime) {
        if (numberToDuration(lhs.number, unit_db.?)) |dur| {
            if (std.mem.eql(u8, op, "+")) return .{ .datetime = rhs.datetime.addDuration(dur) };
        }
    }
    if (lhs == .duration and rhs == .datetime) {
        if (std.mem.eql(u8, op, "+")) return .{ .datetime = rhs.datetime.addDuration(lhs.duration) };
    }
    // Duration +/- Duration
    if (lhs == .duration and rhs == .duration) {
        if (std.mem.eql(u8, op, "+")) return .{ .duration = lhs.duration.add(rhs.duration) };
        if (std.mem.eql(u8, op, "-")) return .{ .duration = lhs.duration.sub(rhs.duration) };
    }
    // Number with duration unit +/- Number with duration unit
    if (lhs == .number and rhs == .number and unit_db != null) {
        const l_dur = numberToDuration(lhs.number, unit_db.?);
        const r_dur = numberToDuration(rhs.number, unit_db.?);
        if (l_dur != null and r_dur != null) {
            if (std.mem.eql(u8, op, "+")) return .{ .duration = l_dur.?.add(r_dur.?) };
            if (std.mem.eql(u8, op, "-")) return .{ .duration = l_dur.?.sub(r_dur.?) };
        }
    }
    // Datetime - Datetime = Duration
    if (lhs == .datetime and rhs == .datetime) {
        if (std.mem.eql(u8, op, "-")) return .{ .duration = lhs.datetime.diff(rhs.datetime) };
    }
    // Datetime comparisons
    if (lhs == .datetime and rhs == .datetime) {
        if (std.mem.eql(u8, op, "==")) return .{ .boolean = lhs.datetime.eql(rhs.datetime) };
        if (std.mem.eql(u8, op, "!=")) return .{ .boolean = !lhs.datetime.eql(rhs.datetime) };
        if (std.mem.eql(u8, op, "<")) return .{ .boolean = lhs.datetime.lessThan(rhs.datetime) };
        if (std.mem.eql(u8, op, "<=")) {
            return .{ .boolean = lhs.datetime.lessThan(rhs.datetime) or lhs.datetime.eql(rhs.datetime) };
        }
        if (std.mem.eql(u8, op, ">")) return .{ .boolean = !lhs.datetime.lessThan(rhs.datetime) and !lhs.datetime.eql(rhs.datetime) };
        if (std.mem.eql(u8, op, ">=")) {
            return .{ .boolean = !lhs.datetime.lessThan(rhs.datetime) };
        }
    }

    // Logical operators
    if (std.mem.eql(u8, op, "&&")) {
        if (lhs != .boolean or rhs != .boolean) return error.TypeMismatch;
        return .{ .boolean = lhs.boolean and rhs.boolean };
    }
    if (std.mem.eql(u8, op, "||")) {
        if (lhs != .boolean or rhs != .boolean) return error.TypeMismatch;
        return .{ .boolean = lhs.boolean or rhs.boolean };
    }

    // Duration comparisons
    if (lhs == .duration and rhs == .duration) {
        const l_secs = lhs.duration.totalSeconds();
        const r_secs = rhs.duration.totalSeconds();
        if (std.mem.eql(u8, op, "==")) return .{ .boolean = l_secs == r_secs };
        if (std.mem.eql(u8, op, "!=")) return .{ .boolean = l_secs != r_secs };
        if (std.mem.eql(u8, op, "<")) return .{ .boolean = l_secs < r_secs };
        if (std.mem.eql(u8, op, "<=")) return .{ .boolean = l_secs <= r_secs };
        if (std.mem.eql(u8, op, ">")) return .{ .boolean = l_secs > r_secs };
        if (std.mem.eql(u8, op, ">=")) return .{ .boolean = l_secs >= r_secs };
    }

    // Comparison operators with unit conversion
    if (std.mem.eql(u8, op, "==") or std.mem.eql(u8, op, "!=") or
        std.mem.eql(u8, op, "<") or std.mem.eql(u8, op, "<=") or
        std.mem.eql(u8, op, ">") or std.mem.eql(u8, op, ">="))
    {
        // Handle boolean-number comparison (for chained comparisons)
        var l_num: ?f64 = null;
        var r_num: ?f64 = null;
        if (lhs == .number) l_num = lhs.number.value;
        if (lhs == .boolean) l_num = if (lhs.boolean) 1.0 else 0.0;
        if (rhs == .number) r_num = rhs.number.value;
        if (rhs == .boolean) r_num = if (rhs.boolean) 1.0 else 0.0;

        if (l_num != null and r_num != null) {
            const l_val = l_num.?;
            var r_val = r_num.?;

            // If both have units, convert rhs to lhs's unit
            if (lhs == .number and rhs == .number and unit_db != null) {
                const l = lhs.number;
                const r = rhs.number;
                if (l.unit != null and r.unit != null) {
                    const db = unit_db.?;
                    if (l.unit.?.sole()) |l_sole| {
                        if (r.unit.?.sole()) |r_sole| {
                            if (std.mem.eql(u8, l_sole.dimension, r_sole.dimension)) {
                                r_val = db.convert(r.value, r_sole, l_sole) catch r.value;
                            }
                        }
                    }
                }
            }

            if (std.mem.eql(u8, op, "==")) return .{ .boolean = l_val == r_val };
            if (std.mem.eql(u8, op, "!=")) return .{ .boolean = l_val != r_val };
            if (std.mem.eql(u8, op, "<")) return .{ .boolean = l_val < r_val };
            if (std.mem.eql(u8, op, "<=")) return .{ .boolean = l_val <= r_val };
            if (std.mem.eql(u8, op, ">")) return .{ .boolean = l_val > r_val };
            if (std.mem.eql(u8, op, ">=")) return .{ .boolean = l_val >= r_val };
        }
    }

    // Comparison operators
    if (std.mem.eql(u8, op, "==")) {
        if (lhs == .number and rhs == .number) return .{ .boolean = lhs.number.eql(rhs.number) };
        if (lhs == .boolean and rhs == .boolean) return .{ .boolean = lhs.boolean == rhs.boolean };
        if (lhs == .string and rhs == .string) return .{ .boolean = std.mem.eql(u8, lhs.string, rhs.string) };
        return .{ .boolean = false };
    }
    if (std.mem.eql(u8, op, "!=")) {
        if (lhs == .number and rhs == .number) return .{ .boolean = !lhs.number.eql(rhs.number) };
        if (lhs == .boolean and rhs == .boolean) return .{ .boolean = lhs.boolean != rhs.boolean };
        if (lhs == .string and rhs == .string) return .{ .boolean = !std.mem.eql(u8, lhs.string, rhs.string) };
        return .{ .boolean = true };
    }

    // Numeric operations
    if (lhs == .number and rhs == .number) {
        const l = lhs.number;
        const r = rhs.number;
        if (std.mem.eql(u8, op, "<")) return .{ .boolean = l.lessThan(r) };
        if (std.mem.eql(u8, op, "<=")) return .{ .boolean = l.lessOrEqual(r) };
        if (std.mem.eql(u8, op, ">")) return .{ .boolean = l.greaterThan(r) };
        if (std.mem.eql(u8, op, ">=")) return .{ .boolean = l.greaterOrEqual(r) };

        // Arithmetic with unit handling
        if (std.mem.eql(u8, op, "+") or std.mem.eql(u8, op, "-")) {
            // Percentage semantics: only right-side percentage means "of left operand"
            // 100 + 10% = 100 + (10% of 100) = 110
            // 10% + 100 = 0.1 + 100 = 100.1 (left percentage is just a fraction)
            if (!l.is_percentage and r.is_percentage) {
                const pct_value = r.value * l.value;
                var result = l;
                result.value = if (std.mem.eql(u8, op, "+")) l.value + pct_value else l.value - pct_value;
                result.is_percentage = false;
                return .{ .number = result };
            }
            // Left-side percentage: treat as plain fraction, fall through to normal addition
            if (l.is_percentage and !r.is_percentage) {
                var result = l;
                result.value = if (std.mem.eql(u8, op, "+")) l.value + r.value else l.value - r.value;
                result.is_percentage = false;
                return .{ .number = result };
            }

            // If both have units, reconcile: larger factor wins
            if (l.unit != null and r.unit != null and unit_db != null) {
                const db = unit_db.?;
                const l_dim = l.unit.?.dimension();
                const r_dim = r.unit.?.dimension();
                if (!l_dim.eql(r_dim)) return error.DimensionMismatch;
                // Convert rhs to lhs's unit
                if (l.unit.?.sole()) |l_sole| {
                    if (r.unit.?.sole()) |r_sole| {
                        // "Larger factor wins": convert the smaller to the larger
                        const l_factor = db.factorOf(l_sole) catch l_sole.factor;
                        const r_factor = db.factorOf(r_sole) catch r_sole.factor;
                        var result: Number = undefined;
                        if (l_factor >= r_factor) {
                            // Keep lhs unit, convert rhs
                            const converted = db.convert(r.value, r_sole, l_sole) catch return error.DimensionMismatch;
                            result = l;
                            result.value = if (std.mem.eql(u8, op, "+")) l.value + converted else l.value - converted;
                        } else {
                            // Keep rhs unit, convert lhs
                            const converted = db.convert(l.value, l_sole, r_sole) catch return error.DimensionMismatch;
                            result = r;
                            result.value = if (std.mem.eql(u8, op, "+")) converted + r.value else converted - r.value;
                        }
                        return .{ .number = result };
                    }
                }
                // Compound unit reconciliation
                if (l.unit.?.sole() == null or r.unit.?.sole() == null) {
                    // Use conversionRatio for compound units
                    const ratio_rhs_to_lhs = db.conversionRatio(r.unit.?, l.unit.?) catch return error.DimensionMismatch;
                    var result: Number = undefined;
                    if (ratio_rhs_to_lhs >= 1.0) {
                        // RHS is larger or equal: convert LHS to RHS unit
                        const ratio_lhs_to_rhs = db.conversionRatio(l.unit.?, r.unit.?) catch return error.DimensionMismatch;
                        const converted = l.value * ratio_lhs_to_rhs;
                        result = r;
                        result.value = if (std.mem.eql(u8, op, "+")) converted + r.value else converted - r.value;
                    } else {
                        // LHS is larger: convert RHS to LHS unit
                        const converted = r.value * ratio_rhs_to_lhs;
                        result = l;
                        result.value = if (std.mem.eql(u8, op, "+")) l.value + converted else l.value - converted;
                    }
                    return .{ .number = result };
                }
            }
            return .{ .number = if (std.mem.eql(u8, op, "+")) l.add(r) else l.sub(r) };
        }
        if (std.mem.eql(u8, op, "*")) {
            var result = l.mul(r);
            result.is_percentage = false;

            // Unit arithmetic
            if (unit_db != null) {
                const db = unit_db.?;
                // Check combination restrictions
                if (l.unit != null and r.unit != null) {
                    // Currency can only combine as a rate (with time in denominator)
                    const l_dim = l.unit.?.dimension();
                    const r_dim = r.unit.?.dimension();
                    if (l_dim.currency != 0 and r_dim.currency != 0) {
                        return error.InvalidArgumentType; // Currency * Currency not allowed
                    }
                    if (l_dim.currency != 0 or r_dim.currency != 0) {
                        // Currency must be combined with a pure time unit (for rate)
                        const other_dim = if (l_dim.currency != 0) r_dim else l_dim;
                        if (other_dim.length != 0 or other_dim.mass != 0 or other_dim.data != 0 or
                            other_dim.temperature != 0 or other_dim.angle != 0 or other_dim.currency != 0)
                        {
                            return error.InvalidArgumentType; // Currency can only combine as rate
                        }
                    }
                    // Temperature with offset can't be in compound units
                    if (l.unit.?.sole()) |l_sole| {
                        if (l_sole.offset != 0) return error.InvalidArgumentType;
                    }
                    if (r.unit.?.sole()) |r_sole| {
                        if (r_sole.offset != 0) return error.InvalidArgumentType;
                    }
                }
                if (l.unit != null and r.unit != null) {
                    // Both have units: reconcile by larger factor, then combine
                    const l_dim = l.unit.?.dimension();
                    const r_dim = r.unit.?.dimension();
                    var l_val = l.value;
                    var r_val = r.value;
                    var l_unit = l.unit.?;
                    var r_unit = r.unit.?;
                    if (l_dim.eql(r_dim)) {
                        // Same dimension: larger factor wins
                        if (l.unit.?.sole()) |l_sole| {
                            if (r.unit.?.sole()) |r_sole| {
                                const l_factor = db.factorOf(l_sole) catch l_sole.factor;
                                const r_factor = db.factorOf(r_sole) catch r_sole.factor;
                                if (l_factor >= r_factor) {
                                    // Keep lhs unit, convert rhs
                                    r_val = db.convert(r.value, r_sole, l_sole) catch r.value;
                                    const terms = try db.allocator().alloc(unit_mod.UnitTerm, 1);
                                    terms[0] = .{ .def = l_sole };
                                    r_unit = unit_mod.CompoundUnit{ .terms = terms };
                                } else {
                                    // Keep rhs unit, convert lhs
                                    l_val = db.convert(l.value, l_sole, r_sole) catch l.value;
                                    const terms = try db.allocator().alloc(unit_mod.UnitTerm, 1);
                                    terms[0] = .{ .def = r_sole };
                                    l_unit = unit_mod.CompoundUnit{ .terms = terms };
                                }
                            }
                        }
                    }
                    result.value = l_val * r_val;
                    result.unit = try l_unit.mul(r_unit, db.allocator());
                } else if (l.unit != null) {
                    result.unit = l.unit;
                } else if (r.unit != null) {
                    result.unit = r.unit;
                }
            }
            return .{ .number = result };
        }
        if (std.mem.eql(u8, op, "/")) {
            var result = try l.div(r);
            result.is_percentage = false;

            // Unit arithmetic
            if (unit_db != null) {
                const db = unit_db.?;
                // Check combination restrictions
                if (l.unit != null and r.unit != null) {
                    const l_dim = l.unit.?.dimension();
                    const r_dim = r.unit.?.dimension();
                    // Currency in numerator: denominator must be pure time OR same currency (cancels)
                    if (l_dim.currency != 0) {
                        if (r_dim.currency != 0) {
                            // Same currency: allow (will cancel to dimensionless)
                        } else if (r_dim.length != 0 or r_dim.mass != 0 or r_dim.data != 0 or
                            r_dim.temperature != 0 or r_dim.angle != 0)
                        {
                            return error.InvalidArgumentType; // Currency rate must be per time
                        }
                    }
                    // Temperature with offset can't be in compound units
                    if (l.unit.?.sole()) |l_sole| {
                        if (l_sole.offset != 0) return error.InvalidArgumentType;
                    }
                    if (r.unit.?.sole()) |r_sole| {
                        if (r_sole.offset != 0) return error.InvalidArgumentType;
                    }
                }
                if (l.unit != null and r.unit != null) {
                    // Both have units: reconcile by larger factor, then combine
                    const l_dim = l.unit.?.dimension();
                    const r_dim = r.unit.?.dimension();
                    var l_val = l.value;
                    var r_val = r.value;
                    var l_unit = l.unit.?;
                    var r_unit = r.unit.?;
                    if (l_dim.eql(r_dim)) {
                        if (l.unit.?.sole()) |l_sole| {
                            if (r.unit.?.sole()) |r_sole| {
                                const l_factor = db.factorOf(l_sole) catch l_sole.factor;
                                const r_factor = db.factorOf(r_sole) catch r_sole.factor;
                                if (l_factor >= r_factor) {
                                    r_val = db.convert(r.value, r_sole, l_sole) catch r.value;
                                    const terms = try db.allocator().alloc(unit_mod.UnitTerm, 1);
                                    terms[0] = .{ .def = l_sole };
                                    r_unit = unit_mod.CompoundUnit{ .terms = terms };
                                } else {
                                    l_val = db.convert(l.value, l_sole, r_sole) catch l.value;
                                    const terms = try db.allocator().alloc(unit_mod.UnitTerm, 1);
                                    terms[0] = .{ .def = r_sole };
                                    l_unit = unit_mod.CompoundUnit{ .terms = terms };
                                }
                            }
                        }
                    }
                    result.value = l_val / r_val;
                    result.unit = try l_unit.div(r_unit, db.allocator());
                } else if (l.unit != null) {
                    result.unit = l.unit;
                } else if (r.unit != null) {
                    // Left is unitless, right has unit: result has right's unit with negated exponents
                    var neg_terms = std.ArrayList(unit_mod.UnitTerm).empty;
                    defer neg_terms.deinit(db.allocator());
                    for (r.unit.?.terms) |term| {
                        try neg_terms.append(db.allocator(), .{ .def = term.def, .exponent = -term.exponent });
                    }
                    const owned = try db.allocator().dupe(unit_mod.UnitTerm, neg_terms.items);
                    result.unit = unit_mod.CompoundUnit{ .terms = owned };
                }
            }
            return .{ .number = result };
        }
        if (std.mem.eql(u8, op, "%")) return .{ .number = try l.mod(r) };
        if (std.mem.eql(u8, op, "^")) {
            // Negative base with non-integer exponent is undefined
            if (l.value < 0 and !r.isInteger()) return error.InvalidArgumentType;
            var result = l.pow(r);

            // Unit arithmetic: raise unit to integer power
            if (unit_db != null and l.unit != null) {
                const db = unit_db.?;
                // Currency and offset units can't be raised to powers
                const l_dim = l.unit.?.dimension();
                if (l_dim.currency != 0) return error.InvalidArgumentType;
                if (l.unit.?.sole()) |l_sole| {
                    if (l_sole.offset != 0) return error.InvalidArgumentType;
                }
                if (r.isInteger()) {
                    const power: i8 = @intFromFloat(r.value);
                    result.unit = try l.unit.?.pow(power, db.allocator());
                } else {
                    return error.InvalidArgumentType; // Cannot raise unit to non-integer power
                }
            }
            return .{ .number = result };
        }
        if (std.mem.eql(u8, op, "<<")) return .{ .number = try l.shiftLeft(r) };
        if (std.mem.eql(u8, op, ">>")) return .{ .number = try l.shiftRight(r) };
        if (std.mem.eql(u8, op, "&")) return .{ .number = l.bitAnd(r) };
        if (std.mem.eql(u8, op, "|")) return .{ .number = l.bitOr(r) };
    }

    return error.TypeMismatch;
}

fn evalUnit(allocator: std.mem.Allocator, u: Expr.UnitExpr, unit_db: ?*unit_mod.UnitDatabase) EvalError!Value {
    const db = unit_db orelse return error.UnknownUnit;

    const base = try eval(allocator, u.expr, unit_db);
    if (base != .number) return error.TypeMismatch;

    // Try findUnit first (sole units)
    if (try db.findUnit(u.unit_name)) |unit_def| {
        // Create a compound unit with a single term
        const terms = try db.allocator().alloc(unit_mod.UnitTerm, 1);
        terms[0] = .{ .def = unit_def };
        const compound = unit_mod.CompoundUnit{ .terms = terms };

        var result = base.number;
        result.unit = compound;
        result.raw_unit = u.unit_name;
        return .{ .number = result };
    }

    // Fall back to findCompounds (compound aliases like mph, kmh, sqm)
    var compounds = try db.findCompounds(u.unit_name);
    defer compounds.deinit(db.allocator());
    if (compounds.items.len > 0) {
        var result = base.number;
        result.unit = compounds.items[0];
        result.raw_unit = u.unit_name;
        return .{ .number = result };
    }

    return error.UnknownUnit;
}

fn evalConversion(allocator: std.mem.Allocator, c: Expr.ConversionExpr, unit_db: ?*unit_mod.UnitDatabase) EvalError!Value {
    const db = unit_db orelse return error.UnknownUnit;

    const base = try eval(allocator, c.expr, unit_db);

    // Handle Datetime values: convert to target timezone
    if (base == .datetime) {
        // Try to resolve target as a timezone
        const tz = timezone_mod.resolve(allocator, c.target_unit) catch {
            return error.TypeMismatch;
        };
        defer allocator.free(tz.transitions);
        defer allocator.free(tz.name);
        // Convert UTC timestamp to local time in target timezone
        const offset = tz.offsetAt(base.datetime.timestamp);
        var result = base.datetime;
        result.timestamp += offset;
        result.utc_offset_seconds = offset;
        result.timezone_name = try allocator.dupe(u8, tz.name);
        return .{ .datetime = result };
    }

    // Handle Duration values: convert to seconds, then to target unit
    if (base == .duration) {
        const target_def = try db.findUnit(c.target_unit) orelse return error.UnknownUnit;
        if (!std.mem.eql(u8, target_def.dimension, unit_mod.dimensions.DURATION)) {
            return error.DimensionMismatch;
        }
        const total_secs = base.duration.totalSeconds();
        const converted = total_secs / target_def.factor;
        const terms = try db.allocator().alloc(unit_mod.UnitTerm, 1);
        terms[0] = .{ .def = target_def };
        const target_compound = unit_mod.CompoundUnit{ .terms = terms };
        var result = Number.init(converted);
        result.unit = target_compound;
        result.raw_unit = c.target_unit;
        result.explicitly_converted = true;
        return .{ .number = result };
    }

    if (base != .number) return error.TypeMismatch;
    if (base.number.unit == null) return error.TypeMismatch;

    const source_compound = base.number.unit.?;

    // If both are sole units, use convert (handles offsets like Celsius→Fahrenheit)
    if (source_compound.sole()) |source_def| {
        if (try db.findUnit(c.target_unit)) |target_def| {
            if (target_def.dimension.len > 0) {
                const converted = db.convert(base.number.value, source_def, target_def) catch {
                    // Try alternative candidates for disambiguation (e.g. oz = mass or fluid)
                    if (base.number.raw_unit) |raw_source| {
                        var src_cands = try db.findUnitCandidates(raw_source);
                        defer src_cands.deinit(db.allocator());
                        var tgt_cands = try db.findUnitCandidates(c.target_unit);
                        defer tgt_cands.deinit(db.allocator());
                        for (src_cands.items) |src_cand| {
                            for (tgt_cands.items) |tgt_cand| {
                                if (!std.mem.eql(u8, src_cand.dimension, tgt_cand.dimension)) continue;
                                if (db.convert(base.number.value, src_cand, tgt_cand)) |conv| {
                                    const terms = try db.allocator().alloc(unit_mod.UnitTerm, 1);
                                    terms[0] = .{ .def = tgt_cand };
                                    var result = base.number;
                                    result.value = conv;
                                    result.unit = .{ .terms = terms };
                                    result.raw_unit = c.target_unit;
                                    result.explicitly_converted = true;
                                    return .{ .number = result };
                                } else |_| {}
                            }
                        }
                    }
                    // Fall back to compound conversion
                    return evalConversionCompound(allocator, base, c.target_unit, db);
                };
                const terms = try db.allocator().alloc(unit_mod.UnitTerm, 1);
                terms[0] = .{ .def = target_def };
                const target_compound = unit_mod.CompoundUnit{ .terms = terms };
                var result = base.number;
                result.value = converted;
                result.unit = target_compound;
                result.raw_unit = c.target_unit;
                result.explicitly_converted = true;
                return .{ .number = result };
            }
        }
    }

    // Compound unit conversion
    return evalConversionCompound(allocator, base, c.target_unit, db);
}

fn evalConversionCompound(allocator: std.mem.Allocator, base: Value, target_unit: []const u8, db: *unit_mod.UnitDatabase) EvalError!Value {
    _ = allocator;
    // Find target compound unit (supports aliases like sqm, kmh, mph)
    var target_compounds = try db.findCompounds(target_unit);
    defer target_compounds.deinit(db.allocator());
    if (target_compounds.items.len == 0) return error.UnknownUnit;
    var target_compound = target_compounds.items[0];

    const source_compound = base.number.unit.?;

    // Allow implicit conversion: "150 km/h to in" → promote target to in/h
    if (source_compound.sole() == null and target_compound.sole() != null) {
        if (source_compound.terms.len > 0 and target_compound.terms.len > 0) {
            const first_dim = source_compound.terms[0].def.dimension;
            const target_dim = target_compound.terms[0].def.dimension;
            if (std.mem.eql(u8, first_dim, target_dim)) {
                // Append remaining source terms to target
                const new_len = target_compound.terms.len + source_compound.terms.len - 1;
                const new_terms = try db.allocator().alloc(unit_mod.UnitTerm, new_len);
                @memcpy(new_terms[0..target_compound.terms.len], target_compound.terms);
                @memcpy(new_terms[target_compound.terms.len..], source_compound.terms[1..]);
                target_compound = .{ .terms = new_terms };
            }
        }
    }

    // Check dimension compatibility
    const source_dim = source_compound.dimension();
    const target_dim = target_compound.dimension();
    if (!source_dim.eql(target_dim)) return error.DimensionMismatch;

    // Compute conversion ratio
    const ratio = db.conversionRatio(source_compound, target_compound) catch return error.DimensionMismatch;

    var result = base.number;
    result.value = base.number.value * ratio;
    result.unit = target_compound;
    result.raw_unit = target_unit;
    result.explicitly_converted = true;
    return .{ .number = result };
}

fn evalFunctionCall(allocator: std.mem.Allocator, fc: Expr.FunctionCall, unit_db: ?*unit_mod.UnitDatabase) EvalError!Value {
    // Evaluate arguments
    var args: std.ArrayList(Value) = .empty;
    defer args.deinit(allocator);
    for (fc.args) |arg_expr| {
        const v = try eval(allocator, arg_expr, unit_db);
        try args.append(allocator, v);
    }

    const name = fc.name;
    const args_slice = args.items;

    // Financial functions (case-insensitive)
    if (std.ascii.eqlIgnoreCase(name, "rri")) {
        if (args_slice.len != 3) return error.InvalidArgumentCount;
        if (args_slice[0] != .number or args_slice[1] != .number or args_slice[2] != .number) return error.InvalidArgumentType;
        const nper = args_slice[0].number.value;
        const pv = args_slice[1].number.value;
        const fv = args_slice[2].number.value;
        if (nper == 0 or pv == 0) return error.InvalidArgumentType;
        const result = std.math.pow(f64, fv / pv, 1.0 / nper) - 1.0;
        return .{ .number = Number.init(result) };
    }
    if (std.ascii.eqlIgnoreCase(name, "effect")) {
        if (args_slice.len != 2) return error.InvalidArgumentCount;
        if (args_slice[0] != .number or args_slice[1] != .number) return error.InvalidArgumentType;
        const rate = args_slice[0].number.value;
        const nper = args_slice[1].number.value;
        if (nper == 0) return error.InvalidArgumentType;
        const result = std.math.pow(f64, 1.0 + rate / nper, nper) - 1.0;
        return .{ .number = Number.init(result) };
    }
    if (std.ascii.eqlIgnoreCase(name, "nominal")) {
        if (args_slice.len != 2) return error.InvalidArgumentCount;
        if (args_slice[0] != .number or args_slice[1] != .number) return error.InvalidArgumentType;
        const eff = args_slice[0].number.value;
        const nper = args_slice[1].number.value;
        if (nper == 0) return error.InvalidArgumentType;
        const result = nper * (std.math.pow(f64, 1.0 + eff, 1.0 / nper) - 1.0);
        return .{ .number = Number.init(result) };
    }

    // Multi-arg math functions (check before single-arg to handle log(x, base))
    if (std.mem.eql(u8, name, "log") and args_slice.len == 2) {
        if (args_slice[0] != .number or args_slice[1] != .number) return error.InvalidArgumentType;
        const x = args_slice[0].number.value;
        const base = args_slice[1].number.value;
        return .{ .number = Number.init(@log(x) / @log(base)) };
    }

    // Math functions that take numbers
    if (functions.isMathFunction(name)) {
        if (args_slice.len != 1 or args_slice[0] != .number) return error.InvalidArgumentType;
        var arg_num = args_slice[0].number;

        // Functions that require plain numbers (no units)
        const plain_only = [_][]const u8{ "sqrt", "cbrt", "ln", "log", "log2", "log10", "exp", "exp2", "exp10",
            "sin", "cos", "tan", "asin", "acos", "atan", "sinh", "cosh", "tanh", "asinh", "acosh", "atanh",
            "floor", "ceil", "round", "trunc", "abs", "gamma", "lgamma", "erf", "erfc" };
        var requires_plain = false;
        for (plain_only) |pn| {
            if (std.mem.eql(u8, name, pn)) {
                requires_plain = true;
                break;
            }
        }
        if (requires_plain and arg_num.unit != null) {
            // Trig functions accept angle units (handled below)
            const is_trig_check = std.mem.eql(u8, name, "sin") or std.mem.eql(u8, name, "cos") or
                std.mem.eql(u8, name, "tan") or std.mem.eql(u8, name, "asin") or std.mem.eql(u8, name, "acos") or
                std.mem.eql(u8, name, "atan") or std.mem.eql(u8, name, "sinh") or std.mem.eql(u8, name, "cosh") or
                std.mem.eql(u8, name, "tanh");
            if (!is_trig_check) return error.InvalidArgumentType;
        }

        // Trig functions: convert angle units to radians
        const trig_names = [_][]const u8{ "sin", "cos", "tan", "asin", "acos", "atan", "sinh", "cosh", "tanh" };
        var is_trig = false;
        for (trig_names) |tn| {
            if (std.mem.eql(u8, name, tn)) {
                is_trig = true;
                break;
            }
        }

        if (is_trig and unit_db != null and arg_num.unit != null) {
            const db = unit_db.?;
            if (arg_num.unit.?.sole()) |unit_def| {
                if (std.mem.eql(u8, unit_def.dimension, unit_mod.dimensions.ANGLE)) {
                    // Convert to radians (the base angle unit)
                    const radian_def = (try db.findUnit("radian")) orelse return error.UnknownUnit;
                    arg_num.value = db.convert(arg_num.value, unit_def, radian_def) catch arg_num.value;
                    arg_num.unit = null;
                }
            }
        }

        const result = functions.callMath(name, arg_num);

        // Domain error checks
        if (std.mem.eql(u8, name, "sqrt") and arg_num.value < 0) return error.InvalidArgumentType;
        if (std.mem.eql(u8, name, "asin") and (arg_num.value < -1 or arg_num.value > 1)) return error.InvalidArgumentType;
        if (std.mem.eql(u8, name, "acos") and (arg_num.value < -1 or arg_num.value > 1)) return error.InvalidArgumentType;
        // log(0) = -inf is valid, not an error
        if (std.mem.eql(u8, name, "acosh") and arg_num.value < 1) return error.InvalidArgumentType;
        if ((std.mem.eql(u8, name, "atanh")) and (arg_num.value <= -1 or arg_num.value >= 1)) return error.InvalidArgumentType;
        if (std.mem.eql(u8, name, "cbrt") and false) {} // cbrt handles negatives
        if (std.mem.eql(u8, name, "gamma") and arg_num.value <= 0 and arg_num.value == @trunc(arg_num.value)) {
            return error.InvalidArgumentType;
        }
        // Negative base with fractional exponent
        if (std.mem.eql(u8, name, "pow") and arg_num.value < 0) {
            // Handled in the multi-arg path
        }

        // Inverse trig functions return angle in radians
        const inverse_trig = [_][]const u8{ "asin", "acos", "atan" };
        var is_inverse = false;
        for (inverse_trig) |tn| {
            if (std.mem.eql(u8, name, tn)) {
                is_inverse = true;
                break;
            }
        }
        if (is_inverse and unit_db != null) {
            const db = unit_db.?;
            if (try db.findUnit("radian")) |rd| {
                const terms = try db.allocator().alloc(unit_mod.UnitTerm, 1);
                terms[0] = .{ .def = rd };
                var result_num = result;
                result_num.unit = .{ .terms = terms };
                return .{ .number = result_num };
            }
        }

        return .{ .number = result };
    }

    // Multi-arg math functions
    if (std.mem.eql(u8, name, "atan2") or std.mem.eql(u8, name, "pow") or
        std.mem.eql(u8, name, "root") or std.mem.eql(u8, name, "nrt") or std.mem.eql(u8, name, "hypot"))
    {
        if (std.mem.eql(u8, name, "hypot")) {
            // hypot can take 2 or 3 args
            if (args_slice.len < 2) return error.InvalidArgumentCount;
            var sum: f64 = 0;
            for (args_slice) |arg| {
                if (arg != .number) return error.InvalidArgumentType;
                var val = arg.number.value;
                // Reconcile units to first arg's unit
                if (unit_db != null and args_slice[0].number.unit != null and arg.number.unit != null) {
                    const db = unit_db.?;
                    const first_dim = args_slice[0].number.unit.?.dimension();
                    const arg_dim = arg.number.unit.?.dimension();
                    if (!first_dim.eql(arg_dim)) return error.DimensionMismatch;
                    if (args_slice[0].number.unit.?.sole()) |first_sole| {
                        if (arg.number.unit.?.sole()) |arg_sole| {
                            val = db.convert(arg.number.value, arg_sole, first_sole) catch arg.number.value;
                        }
                    } else {
                        const ratio = db.conversionRatio(arg.number.unit.?, args_slice[0].number.unit.?) catch arg.number.value;
                        val = arg.number.value * ratio;
                    }
                }
                sum += val * val;
            }
            var result = args_slice[0].number;
            result.value = @sqrt(sum);
            return .{ .number = result };
        }
        if (args_slice.len != 2) return error.InvalidArgumentCount;
        if (args_slice[0] != .number or args_slice[1] != .number) return error.InvalidArgumentType;
        if (std.mem.eql(u8, name, "atan2")) {
            var result = Number.init(std.math.atan2(args_slice[0].number.value, args_slice[1].number.value));
            // atan2 returns an angle in radians
            if (unit_db) |db| {
                if (try db.findUnit("radian")) |rd| {
                    const terms = try db.allocator().alloc(unit_mod.UnitTerm, 1);
                    terms[0] = .{ .def = rd };
                    result.unit = .{ .terms = terms };
                }
            }
            return .{ .number = result };
        }
        if (std.mem.eql(u8, name, "pow")) {
            if (std.mem.eql(u8, name, "pow")) {
                if (args_slice[0].number.unit != null or args_slice[1].number.unit != null) {
                    return error.InvalidArgumentType;
                }
                return .{ .number = args_slice[0].number.pow(args_slice[1].number) };
            }
        }
        if (std.mem.eql(u8, name, "root")) {
            // root(x, n) = x^(1/n), handling negative x with odd n
            const x = args_slice[0].number.value;
            const n = args_slice[1].number.value;
            if (n == 0) return error.InvalidArgumentType;
            if (x < 0 and @rem(n, 2) != 0) {
                // Odd root of negative number
                const abs_result = std.math.pow(f64, -x, 1.0 / n);
                return .{ .number = Number.init(-abs_result) };
            }
            return .{ .number = Number.init(std.math.pow(f64, x, 1.0 / n)) };
        }
        if (std.mem.eql(u8, name, "nrt")) {
            // nrt(x, n) = x^(1/n) — same as root
            const x = args_slice[0].number.value;
            const n = args_slice[1].number.value;
            if (n == 0) return error.InvalidArgumentType;
            if (x < 0 and @rem(n, 2) != 0) {
                const abs_result = std.math.pow(f64, -x, 1.0 / n);
                return .{ .number = Number.init(-abs_result) };
            }
            return .{ .number = Number.init(std.math.pow(f64, x, 1.0 / n)) };
        }
    }

    // gcd with variable args
    if (std.mem.eql(u8, name, "gcd")) {
        if (args_slice.len == 0) return error.InvalidArgumentCount;
        var result: i64 = 0;
        for (args_slice) |arg| {
            if (arg != .number) return error.InvalidArgumentType;
            if (!arg.number.isInteger()) return error.InvalidArgumentType;
            result = gcd(result, @intCast(@abs(arg.number.toInt())));
        }
        return .{ .number = Number.init(@floatFromInt(result)) };
    }

    // min/max with variable args
    if (std.mem.eql(u8, name, "min") or std.mem.eql(u8, name, "max")) {
        if (args_slice.len == 0) return error.InvalidArgumentCount;
        var result = args_slice[0];
        if (result != .number) return error.InvalidArgumentType;
        for (args_slice[1..]) |arg| {
            if (arg != .number) return error.InvalidArgumentType;
            // Reconcile units: convert arg to result's unit if compatible
            var arg_val = arg.number;
            if (unit_db != null and result.number.unit != null and arg.number.unit != null) {
                const db = unit_db.?;
                const r_dim = result.number.unit.?.dimension();
                const a_dim = arg.number.unit.?.dimension();
                if (r_dim.eql(a_dim)) {
                    if (result.number.unit.?.sole()) |r_sole| {
                        if (arg.number.unit.?.sole()) |a_sole| {
                            arg_val.value = db.convert(arg.number.value, a_sole, r_sole) catch arg.number.value;
                            arg_val.unit = result.number.unit;
                        }
                    } else {
                        // Compound unit reconciliation
                        const ratio = db.conversionRatio(arg.number.unit.?, result.number.unit.?) catch arg.number.value;
                        arg_val.value = arg.number.value * ratio;
                        arg_val.unit = result.number.unit;
                    }
                } else {
                    return error.DimensionMismatch;
                }
            }
            // Note: allowing unit vs unitless comparison (unit wins if value is larger)
            if (std.mem.eql(u8, name, "min")) {
                if (arg_val.lessThan(result.number)) result = .{ .number = arg_val };
            } else {
                if (arg_val.greaterThan(result.number)) result = .{ .number = arg_val };
            }
        }
        return result;
    }

    // abs
    if (std.mem.eql(u8, name, "abs")) {
        if (args_slice.len != 1 or args_slice[0] != .number) return error.InvalidArgumentType;
        var result = args_slice[0].number;
        result.value = @abs(result.value);
        return .{ .number = result };
    }

    // round, floor, ceil, trunc
    if (std.mem.eql(u8, name, "round") or std.mem.eql(u8, name, "floor") or std.mem.eql(u8, name, "ceil") or
        std.mem.eql(u8, name, "trunc"))
    {
        if (args_slice.len < 1 or args_slice[0] != .number) return error.InvalidArgumentType;
        var result = args_slice[0].number;
        const v = result.value;
        if (std.mem.eql(u8, name, "round")) {
            if (args_slice.len == 2) {
                if (args_slice[1] != .number) return error.InvalidArgumentType;
                if (!args_slice[1].number.isInteger()) return error.InvalidArgumentType;
                const decimals = args_slice[1].number.toInt();
                const factor = std.math.pow(f64, 10.0, @floatFromInt(decimals));
                result.value = @round(v * factor) / factor;
            } else {
                result.value = @round(v);
            }
        } else if (std.mem.eql(u8, name, "floor")) {
            result.value = @floor(v);
        } else if (std.mem.eql(u8, name, "ceil")) {
            result.value = @ceil(v);
        } else {
            result.value = @trunc(v);
        }
        return .{ .number = result };
    }

    // lcm with variable args
    if (std.mem.eql(u8, name, "lcm")) {
        if (args_slice.len == 0) return error.InvalidArgumentCount;
        var result: i64 = 1;
        for (args_slice) |arg| {
            if (arg != .number) return error.InvalidArgumentType;
            const v: i64 = @intCast(@abs(arg.number.toInt()));
            if (v == 0) return .{ .number = Number.init(0) };
            result = @divTrunc(result * v, gcd(result, v));
        }
        return .{ .number = Number.init(@floatFromInt(result)) };
    }

    // fmod (C-style floating-point remainder)
    if (std.mem.eql(u8, name, "fmod")) {
        if (args_slice.len != 2) return error.InvalidArgumentCount;
        if (args_slice[0] != .number or args_slice[1] != .number) return error.InvalidArgumentType;
        const a = args_slice[0].number.value;
        const b = args_slice[1].number.value;
        if (b == 0) return error.DivisionByZero;
        return .{ .number = Number.init(@rem(a, b)) };
    }

    // factorial / fact
    if (std.mem.eql(u8, name, "fact") or std.mem.eql(u8, name, "factorial")) {
        if (args_slice.len != 1 or args_slice[0] != .number) return error.InvalidArgumentType;
        const x = args_slice[0].number.value;
        if (x < 0) return error.InvalidArgumentType;
        if (x == @trunc(x) and x <= 170) {
            var result: f64 = 1;
            var i: f64 = 2;
            while (i <= x) : (i += 1) result *= i;
            return .{ .number = Number.init(result) };
        }
        return .{ .number = Number.init(gamma(x + 1)) };
    }

    // gamma function
    if (std.mem.eql(u8, name, "gamma")) {
        if (args_slice.len != 1 or args_slice[0] != .number) return error.InvalidArgumentType;
        const x = args_slice[0].number.value;
        if (x <= 0 and x == @trunc(x)) return error.InvalidArgumentType;
        return .{ .number = Number.init(gamma(x)) };
    }

    // lgamma (log of gamma)
    if (std.mem.eql(u8, name, "lgamma")) {
        if (args_slice.len != 1 or args_slice[0] != .number) return error.InvalidArgumentType;
        const g = gamma(args_slice[0].number.value);
        if (g <= 0) return error.InvalidArgumentType;
        return .{ .number = Number.init(@log(g)) };
    }

    // erf / erfc (error function)
    if (std.mem.eql(u8, name, "erf") or std.mem.eql(u8, name, "erfc")) {
        if (args_slice.len != 1 or args_slice[0] != .number) return error.InvalidArgumentType;
        const x = args_slice[0].number.value;
        const result = erfApprox(x);
        if (std.mem.eql(u8, name, "erfc")) {
            return .{ .number = Number.init(1.0 - result) };
        }
        return .{ .number = Number.init(result) };
    }

    // sum (sum of arguments)
    if (std.mem.eql(u8, name, "sum")) {
        if (args_slice.len == 0) return error.InvalidArgumentCount;
        if (args_slice[0] != .number) return error.InvalidArgumentType;
        var result = args_slice[0].number;
        var total: f64 = result.value;
        for (args_slice[1..]) |arg| {
            if (arg != .number) return error.InvalidArgumentType;
            var arg_val = arg.number;
            if (unit_db != null and result.unit != null and arg.number.unit != null) {
                const db = unit_db.?;
                const r_dim = result.unit.?.dimension();
                const a_dim = arg.number.unit.?.dimension();
                if (!r_dim.eql(a_dim)) return error.DimensionMismatch;
                if (result.unit.?.sole()) |r_sole| {
                    if (arg.number.unit.?.sole()) |a_sole| {
                        arg_val.value = db.convert(arg.number.value, a_sole, r_sole) catch arg.number.value;
                    }
                } else {
                    const ratio = db.conversionRatio(arg.number.unit.?, result.unit.?) catch return error.DimensionMismatch;
                    arg_val.value = arg.number.value * ratio;
                }
            } else if (result.unit != null and arg.number.unit == null) {
                return error.DimensionMismatch;
            } else if (result.unit == null and arg.number.unit != null) {
                return error.DimensionMismatch;
            }
            total += arg_val.value;
        }
        result.value = total;
        return .{ .number = result };
    }

    // avg / mean / average
    if (std.mem.eql(u8, name, "avg") or std.mem.eql(u8, name, "mean") or std.mem.eql(u8, name, "average")) {
        if (args_slice.len == 0) return error.InvalidArgumentCount;
        if (args_slice[0] != .number) return error.InvalidArgumentType;
        var result = args_slice[0].number;
        var total: f64 = result.value;
        for (args_slice[1..]) |arg| {
            if (arg != .number) return error.InvalidArgumentType;
            var arg_val = arg.number;
            if (unit_db != null and result.unit != null and arg.number.unit != null) {
                const db = unit_db.?;
                const r_dim = result.unit.?.dimension();
                const a_dim = arg.number.unit.?.dimension();
                if (!r_dim.eql(a_dim)) return error.DimensionMismatch;
                if (result.unit.?.sole()) |r_sole| {
                    if (arg.number.unit.?.sole()) |a_sole| {
                        arg_val.value = db.convert(arg.number.value, a_sole, r_sole) catch arg.number.value;
                    }
                } else {
                    const ratio = db.conversionRatio(arg.number.unit.?, result.unit.?) catch return error.DimensionMismatch;
                    arg_val.value = arg.number.value * ratio;
                }
            } else if (result.unit != null and arg.number.unit == null) {
                return error.DimensionMismatch;
            } else if (result.unit == null and arg.number.unit != null) {
                return error.DimensionMismatch;
            }
            total += arg_val.value;
        }
        result.value = total / @as(f64, @floatFromInt(args_slice.len));
        return .{ .number = result };
    }

    return error.UnknownFunction;
}

fn gcd(a: i64, b: i64) i64 {
    var x: u64 = @intCast(@abs(a));
    var y: u64 = @intCast(@abs(b));
    while (y != 0) {
        const t = y;
        y = x % y;
        x = t;
    }
    return @intCast(x);
}

/// Gamma function using Lanczos approximation.
fn gamma(z: f64) f64 {
    if (z < 0.5) {
        return std.math.pi / (std.math.sin(std.math.pi * z) * gamma(1 - z));
    }
    const z1 = z - 1;
    const g = 7;
    const coeffs = [_]f64{
        0.99999999999980993,
        676.5203681218851,
        -1259.1392167224028,
        771.32342877765313,
        -176.61502916214059,
        12.507343278686905,
        -0.13857109526572012,
        9.9843695780195716e-6,
        1.5056327351493116e-7,
    };
    var x = coeffs[0];
    for (coeffs[1..], 1..) |c, i| {
        x += c / (z1 + @as(f64, @floatFromInt(i)));
    }
    const t = z1 + g + 0.5;
    return @sqrt(2 * std.math.pi) * std.math.pow(f64, t, z1 + 0.5) * @exp(-t) * x;
}

/// Error function approximation (Abramowitz and Stegun 7.1.26).
fn erfApprox(x: f64) f64 {
    const sign: f64 = if (x < 0) -1.0 else 1.0;
    const ax = @abs(x);
    const t = 1.0 / (1.0 + 0.3275911 * ax);
    const y = 1.0 - (((((1.061405429 * t - 1.453152027) * t) + 1.421413741) * t - 0.284496736) * t + 0.254829592) * t * @exp(-ax * ax);
    return sign * y;
}
