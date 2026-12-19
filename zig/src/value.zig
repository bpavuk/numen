const std = @import("std");
const unit_mod = @import("unit.zig");
const datetime_mod = @import("datetime.zig");

pub const NumberOutputFormat = enum {
    decimal,
    hexadecimal,
    binary,
    octal,
};

pub const CompoundUnit = unit_mod.CompoundUnit;

/// A numeric value backed by f64, optionally with an attached unit.
pub const Number = struct {
    value: f64 = 0,
    unit: ?CompoundUnit = null,
    /// The raw unit string as typed (for unresolved/ambiguous units)
    raw_unit: ?[]const u8 = null,
    is_percentage: bool = false,

    pub fn init(v: f64) Number {
        return .{ .value = v };
    }

    pub fn initWithUnit(v: f64, u: CompoundUnit) Number {
        return .{ .value = v, .unit = u };
    }

    pub fn isZero(self: Number) bool {
        return self.value == 0;
    }

    pub fn isNan(self: Number) bool {
        return std.math.isNan(self.value);
    }

    pub fn isInteger(self: Number) bool {
        return std.math.isFinite(self.value) and self.value == @trunc(self.value);
    }

    pub fn toInt(self: Number) i64 {
        if (std.math.isNan(self.value)) return 0;
        const hi: f64 = @floatFromInt(std.math.maxInt(i64));
        const lo: f64 = @floatFromInt(std.math.minInt(i64));
        if (self.value >= hi) return std.math.maxInt(i64);
        if (self.value <= lo) return std.math.minInt(i64);
        return @intFromFloat(self.value);
    }

    pub fn hasUnit(self: Number) bool {
        return self.unit != null;
    }

    pub fn add(self: Number, rhs: Number) Number {
        // For now, only add values; unit reconciliation happens in interpreter
        return .{ .value = self.value + rhs.value, .unit = self.unit orelse rhs.unit };
    }

    pub fn sub(self: Number, rhs: Number) Number {
        return .{ .value = self.value - rhs.value, .unit = self.unit orelse rhs.unit };
    }

    pub fn mul(self: Number, rhs: Number) Number {
        // Unit arithmetic is handled by the interpreter, which has the UnitDatabase.
        // Here we just propagate the left unit if present.
        return .{ .value = self.value * rhs.value, .unit = self.unit orelse rhs.unit };
    }

    pub fn div(self: Number, rhs: Number) !Number {
        if (rhs.isZero()) return error.DivisionByZero;
        return .{ .value = self.value / rhs.value, .unit = self.unit orelse rhs.unit };
    }

    pub fn mod(self: Number, rhs: Number) !Number {
        if (rhs.isZero()) return error.ModuloByZero;
        return .{ .value = @mod(self.value, rhs.value), .unit = self.unit orelse rhs.unit };
    }

    pub fn pow(self: Number, rhs: Number) Number {
        return .{ .value = std.math.pow(f64, self.value, rhs.value), .unit = self.unit };
    }

    pub fn neg(self: Number) Number {
        return .{ .value = -self.value, .unit = self.unit, .raw_unit = self.raw_unit, .is_percentage = self.is_percentage };
    }

    pub fn shiftLeft(self: Number, rhs: Number) !Number {
        const count = rhs.toInt();
        if (count < 0 or count > 63) return error.ShiftOutOfRange;
        const shifted = @as(u64, @bitCast(self.toInt())) << @intCast(count);
        return .{ .value = @floatFromInt(@as(i64, @bitCast(shifted))) };
    }

    pub fn shiftRight(self: Number, rhs: Number) !Number {
        const count = rhs.toInt();
        if (count < 0 or count > 63) return error.ShiftOutOfRange;
        return .{ .value = @floatFromInt(self.toInt() >> @intCast(count)) };
    }

    pub fn bitAnd(self: Number, rhs: Number) Number {
        return .{ .value = @floatFromInt(self.toInt() & rhs.toInt()) };
    }

    pub fn bitOr(self: Number, rhs: Number) Number {
        return .{ .value = @floatFromInt(self.toInt() | rhs.toInt()) };
    }

    pub fn eql(self: Number, rhs: Number) bool {
        return self.value == rhs.value;
    }

    pub fn lessThan(self: Number, rhs: Number) bool {
        return self.value < rhs.value;
    }

    pub fn lessOrEqual(self: Number, rhs: Number) bool {
        return self.value <= rhs.value;
    }

    pub fn greaterThan(self: Number, rhs: Number) bool {
        return self.value > rhs.value;
    }

    pub fn greaterOrEqual(self: Number, rhs: Number) bool {
        return self.value >= rhs.value;
    }

    /// Render the number as a string in the given format.
    pub fn render(self: Number, allocator: std.mem.Allocator, format: NumberOutputFormat) ![]u8 {
        const num_str = switch (format) {
            .decimal => try self.renderDecimal(allocator),
            .hexadecimal => try self.renderBase(allocator, "0x", 16),
            .octal => try self.renderBase(allocator, "0o", 8),
            .binary => try self.renderBase(allocator, "0b", 2),
        };
        defer allocator.free(num_str);

        if (self.unit) |u| {
            const unit_str = try u.render(allocator);
            defer allocator.free(unit_str);
            if (self.is_percentage) {
                return std.fmt.allocPrint(allocator, "{s}%", .{num_str});
            }
            return std.fmt.allocPrint(allocator, "{s}{s}", .{ num_str, unit_str });
        }
        if (self.raw_unit) |raw| {
            return std.fmt.allocPrint(allocator, "{s}{s}", .{ num_str, raw });
        }
        if (self.is_percentage) {
            return std.fmt.allocPrint(allocator, "{s}%", .{num_str});
        }
        return allocator.dupe(u8, num_str);
    }

    fn renderDecimal(self: Number, allocator: std.mem.Allocator) ![]u8 {
        if (std.math.isInf(self.value)) {
            return if (self.value < 0)
                allocator.dupe(u8, "-inf")
            else
                allocator.dupe(u8, "inf");
        }

        if (self.isInteger()) {
            const abs_val = @abs(self.value);
            if (abs_val < 9223372036854775808.0) {
                return std.fmt.allocPrint(allocator, "{d}", .{self.toInt()});
            }
            return std.fmt.allocPrint(allocator, "{d:.0}", .{self.value});
        }

        const formatted = try std.fmt.allocPrint(allocator, "{d:.6}", .{self.value});
        defer allocator.free(formatted);

        var has_nonzero = false;
        for (formatted) |c| {
            if (c >= '1' and c <= '9') {
                has_nonzero = true;
                break;
            }
        }
        if (!has_nonzero and self.value != 0) {
            return std.fmt.allocPrint(allocator, "{d}", .{self.value});
        }

        if (std.mem.indexOfScalar(u8, formatted, '.')) |dot_pos| {
            var last_nonzero = dot_pos;
            for (formatted[dot_pos + 1 ..], dot_pos + 1..) |c, i| {
                if (c != '0') last_nonzero = i;
            }
            if (last_nonzero == dot_pos) {
                return allocator.dupe(u8, formatted[0..dot_pos]);
            }
            return allocator.dupe(u8, formatted[0 .. last_nonzero + 1]);
        }

        return allocator.dupe(u8, formatted);
    }

    fn renderBase(self: Number, allocator: std.mem.Allocator, prefix: []const u8, base: u8) ![]u8 {
        const i = self.toInt();
        const negative = i < 0;
        var magnitude: u64 = @bitCast(i);
        if (negative) magnitude = 0 -% magnitude;

        const formatted = switch (base) {
            16 => try std.fmt.allocPrint(allocator, "{x}", .{magnitude}),
            8 => try std.fmt.allocPrint(allocator, "{o}", .{magnitude}),
            2 => blk: {
                if (magnitude == 0) break :blk try allocator.dupe(u8, "0");
                var buf: [64]u8 = undefined;
                var pos: usize = 64;
                var m = magnitude;
                while (m > 0) {
                    pos -= 1;
                    buf[pos] = if (m % 2 == 0) '0' else '1';
                    m /= 2;
                }
                break :blk try allocator.dupe(u8, buf[pos..]);
            },
            else => unreachable,
        };
        defer allocator.free(formatted);

        if (negative) {
            return std.fmt.allocPrint(allocator, "-{s}{s}", .{ prefix, formatted });
        }
        return std.fmt.allocPrint(allocator, "{s}{s}", .{ prefix, formatted });
    }
};

/// A computed value — the result of evaluating an expression.
pub const Value = union(enum) {
    number: Number,
    boolean: bool,
    string: []const u8,
    datetime: datetime_mod.DateTime,
    duration: datetime_mod.Duration,

    pub fn toString(self: Value, allocator: std.mem.Allocator) ![]u8 {
        return switch (self) {
            .number => |n| n.render(allocator, .decimal),
            .boolean => |b| allocator.dupe(u8, if (b) "true" else "false"),
            .string => |s| allocator.dupe(u8, s),
            .datetime => |dt| dt.toRFC3339(allocator),
            .duration => |d| d.toString(allocator),
        };
    }

    pub fn typeName(self: Value) []const u8 {
        return switch (self) {
            .number => "Number",
            .boolean => "Boolean",
            .string => "Text",
            .datetime => "DateTime",
            .duration => "Duration",
        };
    }
};
