const std = @import("std");
const value = @import("value.zig");

pub const Expr = union(enum) {
    number: value.Number,
    string: []const u8,
    boolean: bool,
    binary: Binary,
    unary: Unary,
    function_call: FunctionCall,
    paren: *Expr,
    /// A number followed by a unit, e.g. "5 km"
    unit: UnitExpr,
    /// A conversion, e.g. "10 m to ft"
    conversion: ConversionExpr,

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
