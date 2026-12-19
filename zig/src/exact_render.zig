const std = @import("std");

/// Render an f64 integer as an exact decimal string.
/// Handles values beyond f64's exact decimal rendering range (e.g. 2^64, 2^100).
/// Uses big.int internally to extract the exact integer value from the f64 bits.
pub fn renderExactInteger(allocator: std.mem.Allocator, value: f64) ![]u8 {
    if (!std.math.isFinite(value)) {
        return if (std.math.isNan(value))
            allocator.dupe(u8, "nan")
        else if (value < 0)
            allocator.dupe(u8, "-inf")
        else
            allocator.dupe(u8, "inf");
    }

    if (value != @trunc(value)) {
        return std.fmt.allocPrint(allocator, "{d}", .{value});
    }

    const abs_val = @abs(value);

    // For small integers that fit in i64, use direct conversion
    if (abs_val <= 9.223372036854776e18) {
        const int_val: i64 = @intFromFloat(value);
        const raw = try std.fmt.allocPrint(allocator, "{d}", .{int_val});
        defer allocator.free(raw);
        return groupDigits(allocator, raw, ",", 3);
    }

    // For larger integers, extract exact bits from f64 and use big.int
    const bits: u64 = @bitCast(value);
    const sign = (bits >> 63) != 0;
    const exponent_bits: u16 = @intCast((bits >> 52) & 0x7FF);
    const mantissa_bits = bits & 0xFFFFFFFFFFFFF;

    if (exponent_bits == 0) {
        return std.fmt.allocPrint(allocator, "{d:.0}", .{value});
    }

    // Value = (2^52 + mantissa_bits) * 2^(exponent_bits - 1023 - 52)
    const mantissa: u64 = (1 << 52) | mantissa_bits;
    const shift: i32 = @as(i32, exponent_bits) - 1023 - 52;

    var big = try std.math.big.int.Managed.init(allocator);
    defer big.deinit();
    try big.set(mantissa);

    if (shift >= 0) {
        // Multiply by 2^shift
        var remaining: u32 = @intCast(shift);
        while (remaining > 0) {
            const chunk: u6 = @intCast(@min(remaining, 63));
            var factor = try std.math.big.int.Managed.init(allocator);
            defer factor.deinit();
            try factor.set(@as(u64, 1) << chunk);
            var new_big = try std.math.big.int.Managed.init(allocator);
            errdefer new_big.deinit();
            try new_big.mul(&big, &factor);
            big.deinit();
            big = new_big;
            remaining -= chunk;
        }
    } else {
        // Divide by 2^(-shift)
        var remaining: u32 = @intCast(-shift);
        while (remaining > 0) {
            const chunk: u6 = @intCast(@min(remaining, 63));
            var factor = try std.math.big.int.Managed.init(allocator);
            defer factor.deinit();
            try factor.set(@as(u64, 1) << chunk);
            var quotient = try std.math.big.int.Managed.init(allocator);
            errdefer quotient.deinit();
            var remainder = try std.math.big.int.Managed.init(allocator);
            defer remainder.deinit();
            try quotient.divFloor(&remainder, &big, &factor);
            big.deinit();
            big = quotient;
            remaining -= chunk;
        }
    }

    if (sign) big.setSign(false);

    const raw = big.toString(allocator, 10, .lower) catch |err| switch (err) {
        error.InvalidBase => unreachable,
        error.OutOfMemory => return error.OutOfMemory,
    };
    defer allocator.free(raw);

    return groupDigits(allocator, raw, ",", 3);
}

fn groupDigits(allocator: std.mem.Allocator, input: []const u8, separator: []const u8, group_size: usize) ![]u8 {
    if (input.len == 0) return allocator.dupe(u8, "");

    var start: usize = 0;
    var negative = false;
    if (input[0] == '-') {
        negative = true;
        start = 1;
    }

    const int_part = input[start..];

    if (int_part.len <= group_size) {
        if (negative) {
            return std.fmt.allocPrint(allocator, "-{s}", .{int_part});
        }
        return allocator.dupe(u8, input);
    }

    var result = std.ArrayList(u8).empty;
    defer result.deinit(allocator);
    if (negative) try result.append(allocator, '-');

    var pos = int_part.len;
    var groups = std.ArrayList([]const u8).empty;
    defer groups.deinit(allocator);

    while (pos > 0) {
        const group_start = if (pos > group_size) pos - group_size else 0;
        try groups.insert(allocator, 0, int_part[group_start..pos]);
        pos = group_start;
    }

    for (groups.items, 0..) |group, i| {
        if (i > 0) try result.appendSlice(allocator, separator);
        try result.appendSlice(allocator, group);
    }

    return result.toOwnedSlice(allocator);
}

// Tests
test "renderExactInteger small" {
    const allocator = std.testing.allocator;
    const result = try renderExactInteger(allocator, 12345.0);
    defer allocator.free(result);
    try std.testing.expectEqualStrings("12,345", result);
}

test "renderExactInteger negative" {
    const allocator = std.testing.allocator;
    const result = try renderExactInteger(allocator, -12345.0);
    defer allocator.free(result);
    try std.testing.expectEqualStrings("-12,345", result);
}

test "renderExactInteger 2^64" {
    const allocator = std.testing.allocator;
    const result = try renderExactInteger(allocator, 18446744073709551616.0);
    defer allocator.free(result);
    try std.testing.expectEqualStrings("18,446,744,073,709,551,616", result);
}

test "renderExactInteger 2^100" {
    const allocator = std.testing.allocator;
    const result = try renderExactInteger(allocator, 1267650600228229401496703205376.0);
    defer allocator.free(result);
    try std.testing.expectEqualStrings("1,267,650,600,228,229,401,496,703,205,376", result);
}
