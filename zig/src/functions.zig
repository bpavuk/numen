const std = @import("std");
const value = @import("value.zig");

const Number = value.Number;

pub fn isMathFunction(name: []const u8) bool {
    const names = [_][]const u8{
        "sin", "cos", "tan", "asin", "acos", "atan",
        "sinh", "cosh", "tanh", "asinh", "acosh", "atanh",
        "log", "ln", "log10", "log2", "log1p",
        "exp", "exp2", "expm1",
        "sqrt", "cbrt",
        "deg", "rad",
        "sign", "sgn",
    };
    for (names) |n| {
        if (std.mem.eql(u8, name, n)) return true;
    }
    return false;
}

pub fn callMath(name: []const u8, arg: Number) Number {
    const x = arg.value;
    if (std.mem.eql(u8, name, "sin")) return Number.init(@sin(x));
    if (std.mem.eql(u8, name, "cos")) return Number.init(@cos(x));
    if (std.mem.eql(u8, name, "tan")) return Number.init(@tan(x));
    if (std.mem.eql(u8, name, "asin")) return Number.init(std.math.asin(x));
    if (std.mem.eql(u8, name, "acos")) return Number.init(std.math.acos(x));
    if (std.mem.eql(u8, name, "atan")) return Number.init(std.math.atan(x));
    if (std.mem.eql(u8, name, "sinh")) return Number.init(std.math.sinh(x));
    if (std.mem.eql(u8, name, "cosh")) return Number.init(std.math.cosh(x));
    if (std.mem.eql(u8, name, "tanh")) return Number.init(std.math.tanh(x));
    if (std.mem.eql(u8, name, "asinh")) return Number.init(std.math.asinh(x));
    if (std.mem.eql(u8, name, "acosh")) return Number.init(std.math.acosh(x));
    if (std.mem.eql(u8, name, "atanh")) return Number.init(std.math.atanh(x));
    // C++ convention: log = log10, ln = natural log
    if (std.mem.eql(u8, name, "log") or std.mem.eql(u8, name, "log10")) return Number.init(@log10(x));
    if (std.mem.eql(u8, name, "ln")) return Number.init(@log(x));
    if (std.mem.eql(u8, name, "log2")) return Number.init(@log2(x));
    if (std.mem.eql(u8, name, "log1p")) return Number.init(@log(x + 1.0));
    if (std.mem.eql(u8, name, "exp")) return Number.init(@exp(x));
    if (std.mem.eql(u8, name, "exp2")) return Number.init(@exp2(x));
    if (std.mem.eql(u8, name, "expm1")) return Number.init(@exp(x) - 1.0);
    if (std.mem.eql(u8, name, "sqrt")) return Number.init(@sqrt(x));
    if (std.mem.eql(u8, name, "cbrt")) return Number.init(std.math.cbrt(x));
    if (std.mem.eql(u8, name, "deg")) return Number.init(x * 180.0 / std.math.pi);
    if (std.mem.eql(u8, name, "rad")) return Number.init(x * std.math.pi / 180.0);
    if (std.mem.eql(u8, name, "sign") or std.mem.eql(u8, name, "sgn")) {
        return Number.init(if (x > 0) 1.0 else if (x < 0) -1.0 else 0.0);
    }
    return arg;
}
