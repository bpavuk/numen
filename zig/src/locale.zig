const std = @import("std");

/// Number formatting locale data.
pub const NumberLocale = struct {
    decimal_point: []const u8 = ".",
    group_separator: []const u8 = ",",
    /// Grouping sizes, right to left. Last value repeats.
    /// e.g. "\x03" means groups of 3. "\x03\x02" means 3 then 2 repeating.
    grouping: []const u8 = "\x03",
};

/// Date/time formatting locale data.
pub const DateTimeLocale = struct {
    /// Date format pattern. Tokens: Y=year, M=month, D=day, H=hour, m=minute, s=second
    date_format: []const u8 = "Y-M-D",
    time_format: []const u8 = "H:m:s",
    /// AM/PM designators (empty means 24-hour clock)
    am_pm: []const u8 = "",
    /// Day names (short), starting from Sunday
    day_names_short: []const []const u8 = &.{ "Sun", "Mon", "Tue", "Wed", "Thu", "Fri", "Sat" },
    /// Month names (short), starting from January
    month_names_short: []const []const u8 = &.{ "Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec" },
};

/// A complete locale definition.
pub const Locale = struct {
    name: []const u8,
    number: NumberLocale,
    datetime: DateTimeLocale,
};

/// Built-in locales.
pub const locales = [_]Locale{
    .{
        .name = "en_US",
        .number = .{
            .decimal_point = ".",
            .group_separator = ",",
            .grouping = "\x03",
        },
        .datetime = .{
            .date_format = "M/D/Y",
            .time_format = "H:m:s",
        },
    },
    .{
        .name = "en_GB",
        .number = .{
            .decimal_point = ".",
            .group_separator = ",",
            .grouping = "\x03",
        },
        .datetime = .{
            .date_format = "D/M/Y",
            .time_format = "H:m:s",
        },
    },
    .{
        .name = "fr_FR",
        .number = .{
            .decimal_point = ",",
            .group_separator = " ",
            .grouping = "\x03",
        },
        .datetime = .{
            .date_format = "D/M/Y",
            .time_format = "H:m:s",
        },
    },
    .{
        .name = "de_DE",
        .number = .{
            .decimal_point = ",",
            .group_separator = ".",
            .grouping = "\x03",
        },
        .datetime = .{
            .date_format = "D.M.Y",
            .time_format = "H:m:s",
        },
    },
    .{
        .name = "ja_JP",
        .number = .{
            .decimal_point = ".",
            .group_separator = ",",
            .grouping = "\x03",
        },
        .datetime = .{
            .date_format = "Y年M月D日",
            .time_format = "H:m:s",
        },
    },
    .{
        .name = "C",
        .number = .{},
        .datetime = .{},
    },
};

/// Resolve a locale by name. Falls back to "C" locale.
pub fn resolve(name: ?[]const u8) Locale {
    const target = name orelse "C";
    for (locales) |loc| {
        if (std.ascii.eqlIgnoreCase(loc.name, target)) return loc;
    }
    // Try without encoding suffix (e.g. "en_US.UTF-8" -> "en_US")
    if (std.mem.indexOfScalar(u8, target, '.')) |dot| {
        const base = target[0..dot];
        for (locales) |loc| {
            if (std.ascii.eqlIgnoreCase(loc.name, base)) return loc;
        }
    }
    // Try with underscore instead of hyphen
    if (std.mem.indexOfScalar(u8, target, '-')) |_| {
        const underscored = target;
        for (locales) |loc| {
            if (std.ascii.eqlIgnoreCase(loc.name, underscored)) return loc;
        }
    }
    // Fall back to C locale
    for (locales) |loc| {
        if (std.mem.eql(u8, loc.name, "C")) return loc;
    }
    return locales[locales.len - 1];
}

/// Format a number according to locale rules.
pub fn formatNumber(allocator: std.mem.Allocator, value: f64, locale: Locale) ![]u8 {
    const nloc = locale.number;

    // Format the number in standard form first
    var buf: [64]u8 = undefined;
    const formatted = try std.fmt.bufPrint(&buf, "{d}", .{value});

    // Apply locale formatting
    return localizeNumber(allocator, formatted, nloc);
}

fn localizeNumber(allocator: std.mem.Allocator, standard: []const u8, nloc: NumberLocale) ![]u8 {
    var result = std.ArrayList(u8).empty;
    defer result.deinit(allocator);

    var i: usize = 0;
    // Handle sign
    if (i < standard.len and standard[i] == '-') {
        try result.append(allocator, '-');
        i += 1;
    }

    // Find the decimal point
    var int_end = i;
    while (int_end < standard.len and std.ascii.isDigit(standard[int_end])) int_end += 1;

    const int_part = standard[i..int_end];

    // Apply digit grouping
    if (nloc.grouping.len > 0 and nloc.group_separator.len > 0 and int_part.len > 0) {
        try appendGrouped(allocator, &result, int_part, nloc.grouping, nloc.group_separator);
    } else {
        try result.appendSlice(allocator, int_part);
    }

    // Decimal part
    if (int_end < standard.len and standard[int_end] == '.') {
        try result.appendSlice(allocator, nloc.decimal_point);
        i = int_end + 1;
        try result.appendSlice(allocator, standard[i..]);
    }

    return result.toOwnedSlice(allocator);
}

fn appendGrouped(
    allocator: std.mem.Allocator,
    result: *std.ArrayList(u8),
    digits: []const u8,
    grouping: []const u8,
    separator: []const u8,
) !void {
    if (digits.len == 0) return;

    var groups = std.ArrayList([]const u8).empty;
    defer groups.deinit(allocator);

    var pos = digits.len;
    var gi: usize = 0;
    while (pos > 0) {
        const g = grouping[@min(gi, grouping.len - 1)];
        const size: usize = if (g == 0 or g == 0xFF) digits.len else g;
        if (size >= pos) {
            try groups.append(allocator, digits[0..pos]);
            pos = 0;
        } else {
            try groups.insert(allocator, 0, digits[pos - size .. pos]);
            pos -= size;
        }
        gi += 1;
    }

    for (groups.items, 0..) |group, idx| {
        if (idx > 0) try result.appendSlice(allocator, separator);
        try result.appendSlice(allocator, group);
    }
}

/// Format a datetime according to locale rules.
pub fn formatDateTime(allocator: std.mem.Allocator, dt: anytype, locale: Locale) ![]u8 {
    _ = dt;
    _ = locale;
    // TODO: implement datetime formatting with locale patterns
    return allocator.dupe(u8, "TODO");
}

// Tests
test "resolve locale by name" {
    const loc = resolve("en_US");
    try std.testing.expectEqualStrings("en_US", loc.name);
    try std.testing.expectEqualStrings(".", loc.number.decimal_point);
    try std.testing.expectEqualStrings(",", loc.number.group_separator);
}

test "resolve locale with encoding" {
    const loc = resolve("fr_FR.UTF-8");
    try std.testing.expectEqualStrings("fr_FR", loc.name);
    try std.testing.expectEqualStrings(",", loc.number.decimal_point);
}

test "resolve unknown locale falls back to C" {
    const loc = resolve("xx_YY");
    try std.testing.expectEqualStrings("C", loc.name);
}

test "format number with grouping" {
    const allocator = std.testing.allocator;
    const loc = resolve("en_US");
    const result = try formatNumber(allocator, 1234567.89, loc);
    defer allocator.free(result);
    try std.testing.expectEqualStrings("1,234,567.89", result);
}

test "format number French locale" {
    const allocator = std.testing.allocator;
    const loc = resolve("fr_FR");
    const result = try formatNumber(allocator, 1234567.89, loc);
    defer allocator.free(result);
    try std.testing.expectEqualStrings("1 234 567,89", result);
}

test "format number German locale" {
    const allocator = std.testing.allocator;
    const loc = resolve("de_DE");
    const result = try formatNumber(allocator, 1234567.89, loc);
    defer allocator.free(result);
    try std.testing.expectEqualStrings("1.234.567,89", result);
}
