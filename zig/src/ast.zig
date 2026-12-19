const std = @import("std");
const value = @import("value.zig");
const datetime_mod = @import("datetime.zig");

pub const Expr = union(enum) {
    number: value.Number,
    string: []const u8,
    boolean: bool,
    binary: Binary,
    unary: Unary,
    function_call: FunctionCall,
    paren: *Expr,
    unit: UnitExpr,
    conversion: ConversionExpr,
    datetime: datetime_mod.DateTime,
    duration: datetime_mod.Duration,
    percent: *Expr,
    /// Number format conversion: "256 to hex", "0xFF to dec"
    format_conversion: FormatConversionExpr,

    pub const FormatConversionExpr = struct {
        expr: *Expr,
        format: []const u8, // "hex", "binary", "octal", "dec", "decimal"
    };

    pub const Binary = struct {
        op: []const u8,
        lhs: *Expr,
        rhs: *Expr,
    };

    pub const Unary = struct {
        op: []const u8,
        operand: *Expr,
    };

    pub const FunctionCall = struct {
        name: []const u8,
        args: []*Expr,
    };

    pub const UnitExpr = struct {
        expr: *Expr,
        unit_name: []const u8,
    };

    pub const ConversionExpr = struct {
        expr: *Expr,
        target_unit: []const u8,
    };
};
