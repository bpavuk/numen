const std = @import("std");
const lexer_mod = @import("lexer.zig");
const ast_mod = @import("ast.zig");
const value = @import("value.zig");
const unit_mod = @import("unit.zig");
const datetime_mod = @import("datetime.zig");

const Token = lexer_mod.Token;
const TokenType = lexer_mod.TokenType;
const Expr = ast_mod.Expr;

pub const ParseError = error{
    UnexpectedToken,
    UnexpectedEndOfInput,
    InvalidExpression,
    OutOfMemory,
};

const OperatorDef = struct {
    id: []const u8,
    aliases: []const []const u8,
    precedence: i32,
    right_associative: bool = false,
};

const operators = [_]OperatorDef{
    .{ .id = "||", .aliases = &.{"||"}, .precedence = -1 },
    .{ .id = "&&", .aliases = &.{"&&"}, .precedence = 0 },
    .{ .id = "==", .aliases = &.{"=="}, .precedence = 1, .right_associative = true },
    .{ .id = "!=", .aliases = &.{"!="}, .precedence = 1, .right_associative = true },
    .{ .id = ">", .aliases = &.{">"}, .precedence = 1, .right_associative = true },
    .{ .id = ">=", .aliases = &.{">="}, .precedence = 1, .right_associative = true },
    .{ .id = "<", .aliases = &.{"<"}, .precedence = 1, .right_associative = true },
    .{ .id = "<=", .aliases = &.{"<="}, .precedence = 1, .right_associative = true },
    .{ .id = ">>", .aliases = &.{">>"}, .precedence = 2 },
    .{ .id = "<<", .aliases = &.{"<<"}, .precedence = 2 },
    .{ .id = "|", .aliases = &.{"|"}, .precedence = 2 },
    .{ .id = "&", .aliases = &.{"&"}, .precedence = 2 },
    .{ .id = "+", .aliases = &.{ "+", "add", "plus" }, .precedence = 3 },
    .{ .id = "-", .aliases = &.{ "-", "minus" }, .precedence = 3 },
    .{ .id = "*", .aliases = &.{ "*", "mul" }, .precedence = 4 },
    .{ .id = "/", .aliases = &.{ "/", "div" }, .precedence = 4 },
    .{ .id = "%", .aliases = &.{ "%", "mod", "modulo" }, .precedence = 4 },
    .{ .id = "^", .aliases = &.{ "^", "**", "pow", "power" }, .precedence = 5, .right_associative = true },
};

fn findOperator(op: []const u8) ?OperatorDef {
    for (operators) |def| {
        if (std.mem.eql(u8, def.id, op)) return def;
        for (def.aliases) |alias| {
            if (std.mem.eql(u8, alias, op)) return def;
        }
    }
    return null;
}

pub const Parser = struct {
    arena: std.heap.ArenaAllocator,
    lexer: lexer_mod.Lexer,
    unit_db: ?*unit_mod.UnitDatabase = null,
    current: ?Token = null,
    has_current: bool = false,
    now: i64 = 0,

    pub fn init(self: *Parser, backing_allocator: std.mem.Allocator, input: []const u8) void {
        self.arena = std.heap.ArenaAllocator.init(backing_allocator);
        self.lexer = lexer_mod.Lexer.init(self.arena.allocator(), input);
        self.unit_db = null;
        self.current = null;
        self.has_current = false;
    }

    pub fn initWithUnits(self: *Parser, backing_allocator: std.mem.Allocator, input: []const u8, unit_db: *unit_mod.UnitDatabase) void {
        self.arena = std.heap.ArenaAllocator.init(backing_allocator);
        self.lexer = lexer_mod.Lexer.init(self.arena.allocator(), input);
        self.unit_db = unit_db;
        self.current = null;
        self.has_current = false;
    }

    pub fn deinit(self: *Parser) void {
        self.arena.deinit();
    }

    pub fn setNow(self: *Parser, timestamp: i64) void {
        self.now = timestamp;
    }

    pub fn parse(self: *Parser) ParseError!*Expr {
        return self.parseExpression(-1);
    }

    fn allocator(self: *Parser) std.mem.Allocator {
        return self.arena.allocator();
    }

    fn advance(self: *Parser) ParseError!void {
        self.current = try self.lexer.next();
        self.has_current = self.current != null;
    }

    fn peek(self: *Parser) ParseError!?Token {
        if (!self.has_current) {
            self.current = try self.lexer.next();
            self.has_current = self.current != null;
        }
        return self.current;
    }

    /// Look ahead n tokens without consuming. peak(0) = current token.
    fn peak(self: *Parser, n: usize) ParseError!?Token {
        const saved_cursor = self.lexer.cursor;
        const saved_current = self.current;
        const saved_has = self.has_current;
        defer {
            self.lexer.cursor = saved_cursor;
            self.current = saved_current;
            self.has_current = saved_has;
        }

        // Ensure we have a current token
        if (!self.has_current) {
            self.current = try self.lexer.next();
            self.has_current = self.current != null;
        }

        if (n == 0) return self.current;

        // Lex n more tokens
        var result: ?Token = self.current;
        for (0..n) |_| {
            result = try self.lexer.next();
            if (result == null) return null;
        }
        return result;
    }

    // ============ Datetime Parsing ============

    const ParsedTime = struct {
        hours: ?u8 = null,
        minutes: ?u8 = null,
        seconds: ?u8 = null,
    };

    const DateTimeLiteral = struct {
        year: ?i32 = null,
        month: ?u8 = null,
        day: ?u8 = null,
        time: ?ParsedTime = null,
        utc_offset_seconds: ?i32 = null,
    };

    fn clockComponent(v: f64, max: u8) ?u8 {
        if (v < 0 or v > @as(f64, @floatFromInt(max))) return null;
        const truncated = @trunc(v);
        if (truncated != v) return null;
        return @intFromFloat(truncated);
    }

    fn asYear(v: f64) ?i32 {
        if (v < 0 or v > 2100) return null;
        const truncated = @trunc(v);
        if (truncated != v) return null;
        return @intFromFloat(truncated);
    }

    fn isMonthName(s: []const u8) ?u8 {
        const months = [_][]const u8{
            "jan", "january", "feb", "february", "mar", "march", "apr", "april",
            "may", "jun", "june", "jul", "july", "aug", "august", "sep", "september",
            "oct", "october", "nov", "november", "dec", "december",
        };
        const month_nums = [_]u8{ 1, 1, 2, 2, 3, 3, 4, 4, 5, 6, 6, 7, 7, 8, 8, 9, 9, 10, 10, 11, 11, 12, 12 };
        for (months, month_nums) |name, num| {
            if (std.ascii.eqlIgnoreCase(s, name)) return num;
        }
        return null;
    }

    fn isMeridiem(s: []const u8) ?bool {
        if (std.ascii.eqlIgnoreCase(s, "am")) return false;
        if (std.ascii.eqlIgnoreCase(s, "pm")) return true;
        return null;
    }

    fn isOrdinalSuffix(s: []const u8) bool {
        return std.mem.eql(u8, s, "st") or std.mem.eql(u8, s, "nd") or
            std.mem.eql(u8, s, "rd") or std.mem.eql(u8, s, "th");
    }

    /// Parse RFC 3339 / ISO 8601: YYYY-MM-DDTHH:MM[:SS][Z|±HH:MM]
    /// Consumes tokens only on success.
    fn parseRFC3339(self: *Parser) ParseError!?DateTimeLiteral {
        // Pattern: number, -, number, -, number, T, number, :, number, [:, number], [Z|±HH:MM]
        const year_tok = try self.peak(0) orelse return null;
        if (year_tok.type != .number) return null;

        const sep1 = try self.peak(1) orelse return null;
        if (sep1.type != .operator or !std.mem.eql(u8, sep1.data.operator, "-")) return null;
        if (!year_tok.isAdjacent(sep1)) return null;

        const month_tok = try self.peak(2) orelse return null;
        if (month_tok.type != .number) return null;
        if (!sep1.isAdjacent(month_tok)) return null;

        const sep2 = try self.peak(3) orelse return null;
        if (sep2.type != .operator or !std.mem.eql(u8, sep2.data.operator, "-")) return null;
        if (!month_tok.isAdjacent(sep2)) return null;

        const day_tok = try self.peak(4) orelse return null;
        if (day_tok.type != .number) return null;
        if (!sep2.isAdjacent(day_tok)) return null;

        const t_tok = try self.peak(5) orelse return null;
        if (t_tok.type != .string or !std.ascii.eqlIgnoreCase(t_tok.data.string, "T")) return null;
        if (!day_tok.isAdjacent(t_tok)) return null;

        const hour_tok = try self.peak(6) orelse return null;
        if (hour_tok.type != .number) return null;
        if (!t_tok.isAdjacent(hour_tok)) return null;

        const sep3 = try self.peak(7) orelse return null;
        if (sep3.type != .operator or !std.mem.eql(u8, sep3.data.operator, ":")) return null;
        if (!hour_tok.isAdjacent(sep3)) return null;

        const min_tok = try self.peak(8) orelse return null;
        if (min_tok.type != .number) return null;
        if (!sep3.isAdjacent(min_tok)) return null;

        // Validate components
        const year_val = year_tok.data.number.n.value;
        const month_val = month_tok.data.number.n.value;
        const day_val = day_tok.data.number.n.value;
        const hour_val = hour_tok.data.number.n.value;
        const min_val = min_tok.data.number.n.value;

        const yr = asYear(year_val) orelse return null;
        const mon = clockComponent(month_val, 12) orelse return null;
        const day = clockComponent(day_val, 31) orelse return null;
        const hr = clockComponent(hour_val, 23) orelse return null;
        const min = clockComponent(min_val, 59) orelse return null;

        if (mon < 1 or day < 1) return null;

        var result: DateTimeLiteral = .{
            .year = yr,
            .month = mon,
            .day = day,
            .time = .{ .hours = hr, .minutes = min },
        };

        var consumed: usize = 9; // year, -, month, -, day, T, hour, :, min

        // Optional seconds (may have fractional part: 00.5)
        if (try self.peak(9)) |colon_tok| {
            if (colon_tok.type == .operator and std.mem.eql(u8, colon_tok.data.operator, ":")) {
                if (try self.peak(10)) |sec_tok| {
                    if (sec_tok.type == .number) {
                        const sec_val = sec_tok.data.number.n.value;
                        // Truncate fractional seconds (C++: std::trunc)
                        const sec = clockComponent(@trunc(sec_val), 60) orelse return null;
                        result.time.?.seconds = sec;
                        consumed += 2;
                    }
                }
            }
        }

        // Optional timezone: Z or ±HH:MM or ±HHMM
        const tz_idx = consumed;
        if (try self.peak(tz_idx)) |tz_tok| {
            if (tz_tok.type == .string and std.mem.eql(u8, tz_tok.data.string, "Z")) {
                result.utc_offset_seconds = 0;
                consumed += 1;
            } else if (tz_tok.type == .operator and
                (std.mem.eql(u8, tz_tok.data.operator, "+") or std.mem.eql(u8, tz_tok.data.operator, "-"))) {
                // ±HH:MM or ±HHMM
                const sign: i32 = if (std.mem.eql(u8, tz_tok.data.operator, "+")) 1 else -1;
                consumed += 1; // sign
                var offset_hours: i32 = 0;
                var offset_mins: i32 = 0;
                if (try self.peak(consumed)) |oh_tok| {
                    if (oh_tok.type == .number) {
                        offset_hours = @intFromFloat(oh_tok.data.number.n.value);
                        consumed += 1; // hours
                        if (try self.peak(consumed)) |colon_tok2| {
                            if (colon_tok2.type == .operator and std.mem.eql(u8, colon_tok2.data.operator, ":")) {
                                consumed += 1; // colon
                                if (try self.peak(consumed)) |om_tok| {
                                    if (om_tok.type == .number) {
                                        offset_mins = @intFromFloat(om_tok.data.number.n.value);
                                        consumed += 1; // minutes
                                    }
                                }
                            }
                        }
                    }
                }
                result.utc_offset_seconds = sign * (offset_hours * 3600 + offset_mins * 60);
            }
        }

        // Consume tokens
        for (0..consumed) |_| try self.advance();
        return result;
    }

    /// Parse YYYY/MM/DD or MM/DD/YYYY or DD/MM/YYYY with / or - separators.
    /// Requires adjacent tokens (no spaces). Consumes tokens only on success.
    fn parseNumericDate(self: *Parser) ParseError!?DateTimeLiteral {
        const n1 = try self.peak(0) orelse return null;
        if (n1.type != .number) return null;

        const s1 = try self.peak(1) orelse return null;
        if (s1.type != .operator) return null;
        if (!std.mem.eql(u8, s1.data.operator, "/") and !std.mem.eql(u8, s1.data.operator, "-")) return null;
        if (!n1.isAdjacent(s1)) return null;

        const n2 = try self.peak(2) orelse return null;
        if (n2.type != .number) return null;
        if (!s1.isAdjacent(n2)) return null;

        const s2 = try self.peak(3) orelse return null;
        if (s2.type != .operator) return null;
        if (!std.mem.eql(u8, s2.data.operator, "/") and !std.mem.eql(u8, s2.data.operator, "-")) return null;
        if (!n2.isAdjacent(s2)) return null;

        const n3 = try self.peak(4) orelse return null;
        if (n3.type != .number) return null;
        if (!s2.isAdjacent(n3)) return null;

        const v1 = n1.data.number.n.value;
        const v2 = n2.data.number.n.value;
        const v3 = n3.data.number.n.value;

        // Reject negative or non-integer values
        if (v1 < 0 or v2 < 0 or v3 < 0) return null;
        if (@trunc(v1) != v1 or @trunc(v2) != v2 or @trunc(v3) != v3) return null;

        // Avoid conflict with arithmetic like 2024-1-18
        if (v1 <= 9 and n1.raw[0] != '0') return null;
        if (v2 <= 9 and n2.raw[0] != '0') return null;
        if (v3 <= 9 and n3.raw[0] != '0') return null;

        const isMonth = struct {
            fn f(n: f64) bool {
                return n >= 1 and n <= 12;
            }
        }.f;
        const isDay = struct {
            fn f(n: f64) bool {
                return n >= 1 and n <= 31;
            }
        }.f;
        const isYear = struct {
            fn f(n: f64) bool {
                return n >= 0 and n <= 2100;
            }
        }.f;

        var result: DateTimeLiteral = .{};

        // YYYY/MM/DD
        if (isYear(v1) and isMonth(v2) and isDay(v3)) {
            result.year = @intFromFloat(v1);
            result.month = @intFromFloat(v2);
            result.day = @intFromFloat(v3);
        } else if (isDay(v1) and isMonth(v2) and isYear(v3)) {
            // DD/MM/YYYY
            result.day = @intFromFloat(v1);
            result.month = @intFromFloat(v2);
            result.year = @intFromFloat(v3);
        } else if (isMonth(v1) and isDay(v2) and isYear(v3)) {
            // MM/DD/YYYY
            result.month = @intFromFloat(v1);
            result.day = @intFromFloat(v2);
            result.year = @intFromFloat(v3);
        } else {
            return null;
        }

        // Commit: consume 5 tokens
        for (0..5) |_| try self.advance();
        return result;
    }

    /// Parse time of day: HH:MM:SS, HH:MM, Ham, H:MMam/pm
    /// Consumes tokens only on success.
    fn parseTimeOfDay(self: *Parser, afterDate: bool) ParseError!?ParsedTime {
        const saved_cursor = self.lexer.cursor;
        const saved_current = self.current;
        const saved_has = self.has_current;
        var success = false;
        defer {
            if (!success) {
                self.lexer.cursor = saved_cursor;
                self.current = saved_current;
                self.has_current = saved_has;
            }
        }

        // Optional "at" prefix
        if (try self.peak(0)) |tok| {
            if (tok.type == .string and std.ascii.eqlIgnoreCase(tok.data.string, "at")) {
                try self.advance();
            }
        }

        var time: ParsedTime = .{};

        const head = try self.peak(0) orelse return null;
        if (head.type != .number) return null;

        const head_val = head.data.number.n.value;
        const hours = clockComponent(head_val, 23) orelse return null;
        time.hours = hours;

        // Check for separator (: or h)
        const sep = try self.peak(1) orelse {
            // No separator — check for am/pm
            if (try self.peak(1)) |meridiem_tok| {
                if (meridiem_tok.type == .string) {
                    if (isMeridiem(meridiem_tok.data.string)) |is_pm| {
                        try self.advance();
                        try self.advance();
                        var h = hours % 12;
                        if (is_pm) h += 12;
                        time.hours = h;
                        success = true;
                        return time;
                    }
                }
            }
            if (afterDate) {
                try self.advance();
                success = true;
                return time;
            }
            return null;
        };

        if (sep.type != .operator) {
            // Might be am/pm directly after number
            if (sep.type == .string) {
                if (isMeridiem(sep.data.string)) |is_pm| {
                    try self.advance();
                    try self.advance();
                    var h = hours % 12;
                    if (is_pm) h += 12;
                    time.hours = h;
                    success = true;
                    return time;
                }
            }
            if (afterDate) {
                try self.advance();
                success = true;
                return time;
            }
            return null;
        }

        const is_colon = std.mem.eql(u8, sep.data.operator, ":");
        const is_h = std.mem.eql(u8, sep.data.operator, "h");

        if (!is_colon and !is_h) {
            if (afterDate) {
                try self.advance();
                success = true;
                return time;
            }
            return null;
        }

        // "h" separator requires adjacency and minutes
        if (is_h) {
            if (!head.isAdjacent(sep)) return null;
            if (!afterDate) {
                const mins = try self.peak(2) orelse return null;
                if (mins.type != .number or !sep.isAdjacent(mins)) return null;
            }
        }

        try self.advance(); // consume head
        try self.advance(); // consume separator

        // Minutes
        if (try self.peak(0)) |mins_tok| {
            if (mins_tok.type == .number) {
                const mins_val = mins_tok.data.number.n.value;
                const mins = clockComponent(mins_val, 59) orelse return null;
                time.minutes = mins;
                try self.advance();
            }
        }

        // Optional seconds
        if (try self.peak(0)) |colon_tok| {
            if (colon_tok.type == .operator and std.mem.eql(u8, colon_tok.data.operator, ":")) {
                try self.advance(); // consume :
                if (try self.peak(0)) |secs_tok| {
                    if (secs_tok.type == .number) {
                        const secs_val = secs_tok.data.number.n.value;
                        const secs = clockComponent(secs_val, 60) orelse return null;
                        time.seconds = secs;
                        try self.advance();
                    }
                }
            }
        }

        // Check for am/pm
        if (try self.peak(0)) |meridiem_tok| {
            if (meridiem_tok.type == .string) {
                if (isMeridiem(meridiem_tok.data.string)) |is_pm| {
                    try self.advance();
                    var h = (time.hours orelse 0) % 12;
                    if (is_pm) h += 12;
                    time.hours = h;
                }
            }
        }

        success = true;
        return time;
    }

    /// Parse natural language date: "Jan 18 2025", "18 Jan 2001", "march 3rd", etc.
    /// Consumes tokens only on success.
    fn parseNaturalDate(self: *Parser) ParseError!?DateTimeLiteral {
        var result: DateTimeLiteral = .{};
        var has_month = false;
        var has_day = false;
        var has_year = false;
        var tokens_consumed: usize = 0;

        // Try up to 5 tokens
        for (0..5) |i| {
            const tok = try self.peak(i) orelse break;

            if (tok.type == .operator and std.mem.eql(u8, tok.data.operator, ",")) {
                tokens_consumed += 1;
                continue;
            }
            if (tok.type == .string and std.ascii.eqlIgnoreCase(tok.data.string, "the")) {
                tokens_consumed += 1;
                continue;
            }
            if (tok.type == .string and std.ascii.eqlIgnoreCase(tok.data.string, "of")) {
                tokens_consumed += 1;
                continue;
            }

            if (tok.type == .number) {
                const val = tok.data.number.n.value;

                // Check if next is am/pm — then this is a time, not a date
                if (try self.peak(i + 1)) |next_tok| {
                    if (next_tok.type == .string and isMeridiem(next_tok.data.string) != null) break;
                }

                if (!has_day and val >= 1 and val <= 31 and @trunc(val) == val) {
                    // Check for ordinal suffix
                    if (try self.peak(i + 1)) |next_tok| {
                        if (next_tok.type == .string and isOrdinalSuffix(next_tok.data.string)) {
                            tokens_consumed += 1;
                        }
                    }
                    result.day = @intFromFloat(val);
                    has_day = true;
                } else if (!has_year and val >= 1000 and val <= 2100 and @trunc(val) == val) {
                    result.year = @intFromFloat(val);
                    has_year = true;
                } else {
                    break;
                }
                tokens_consumed += 1;
            } else if (tok.type == .string) {
                // Skip ordinal suffix tokens (already consumed with preceding number)
                if (isOrdinalSuffix(tok.data.string)) {
                    tokens_consumed += 1;
                    continue;
                }
                if (isMonthName(tok.data.string)) |month_num| {
                    result.month = month_num;
                    has_month = true;
                    tokens_consumed += 1;
                } else {
                    break;
                }
            } else {
                break;
            }
        }

        // If month and (day or year), it's a date
        if (has_month and (has_day or has_year)) {
            if (has_month and has_year and !has_day) {
                result.day = 1;
            }
            // Consume the tokens
            for (0..tokens_consumed) |_| try self.advance();
            return result;
        }

        return null;
    }

    /// Try to parse a datetime at the current position. Returns a DateTime AST node or null.
    /// Consumes tokens only on success.
    fn tryParseDateTimeExpr(self: *Parser) ParseError!?*Expr {
        const saved_cursor = self.lexer.cursor;
        const saved_current = self.current;
        const saved_has = self.has_current;
        var success = false;
        defer {
            if (!success) {
                self.lexer.cursor = saved_cursor;
                self.current = saved_current;
                self.has_current = saved_has;
            }
        }

        var lit: DateTimeLiteral = .{};
        var found = false;

        // Try time first (C++ parseDate: time before date)
        var saved_time: ?ParsedTime = null;
        if (try self.parseTimeOfDay(false)) |t| {
            saved_time = t;
        }

        // Then try to parse a date
        if (try self.parseRFC3339()) |d| {
            lit = d;
            if (lit.time == null) lit.time = saved_time;
            found = true;
        } else if (try self.parseNumericDate()) |d| {
            lit = d;
            if (lit.time == null) lit.time = saved_time;
            found = true;
        } else if (try self.parseNaturalDate()) |d| {
            lit = d;
            if (lit.time == null) lit.time = saved_time;
            found = true;
        }

        if (found) {
            // After a date, try to parse time
            if (try self.parseTimeOfDay(true)) |t| {
                lit.time = t;
            }
        } else if (saved_time != null) {
            lit.time = saved_time;
            found = true;
        }

        if (!found) return null;

        // Build DateTime from the literal
        const now = if (self.now != 0) self.now else std.time.timestamp();
        const today_days = @divFloor(now, 86400);
        const civil = datetime_mod.daysToCivil(today_days);

        const year = lit.year orelse civil.year;
        const month = lit.month orelse civil.month;
        const day = lit.day orelse civil.day;

        var hour: u8 = 0;
        var minute: u8 = 0;
        var second: u8 = 0;
        if (lit.time) |t| {
            hour = t.hours orelse 0;
            minute = t.minutes orelse 0;
            second = t.seconds orelse 0;
        }

        const days = datetime_mod.civilToDays(year, month, day);
        const secs_of_day = @as(i64, hour) * 3600 + @as(i64, minute) * 60 + second;
        var timestamp = days * 86400 + secs_of_day;

        // Apply UTC offset: input time is UTC, offset converts to target timezone
        const offset_secs: i64 = if (lit.utc_offset_seconds) |o| o else 0;
        timestamp += offset_secs;

        const dt = datetime_mod.DateTime{
            .timestamp = timestamp,
            .nanosecond = 0,
            .utc_offset_seconds = if (lit.utc_offset_seconds) |o| o else null,
        };

        const node = try self.allocator().create(Expr);
        node.* = .{ .datetime = dt };
        success = true;
        return node;
    }

    fn parseExpression(self: *Parser, min_prec: i32) ParseError!*Expr {
        var lhs = try self.parseUnary();

        while (true) {
            const tok = try self.peek() orelse break;

            var op_str: []const u8 = undefined;
            var op_def: OperatorDef = undefined;
            var implicit = false;

            if (tok.type == .operator) {
                op_str = tok.data.operator;
                // Postfix percent vs modulo: check adjacency and what follows
                if (std.mem.eql(u8, op_str, "%") and min_prec <= 4) {
                    // Check the character before % in the raw input
                    const is_adjacent = tok.start > 0 and !std.ascii.isWhitespace(self.lexer.data[tok.start - 1]);
                    // Check what follows %: if it's a digit, it's modulo (10%3)
                    const followed_by_digit = tok.end < self.lexer.data.len and std.ascii.isDigit(self.lexer.data[tok.end]);

                    if (is_adjacent and !followed_by_digit) {
                        // Save state to peek ahead for "of"
                        const old_cursor = self.lexer.cursor;
                        const old_has = self.has_current;
                        const old_current = self.current;

                        try self.advance(); // consume %
                        var is_of = false;
                        if (try self.peek()) |next_tok| {
                            if (next_tok.type == .string and std.mem.eql(u8, next_tok.data.string, "of")) {
                                is_of = true;
                            }
                        }

                        if (is_of) {
                            try self.advance(); // consume "of"
                            const rhs = try self.parseExpression(4);
                            const percent_node = try self.allocator().create(Expr);
                            percent_node.* = .{ .percent = lhs };
                            const binary = try self.allocator().create(Expr.Binary);
                            binary.* = .{ .op = "*", .lhs = percent_node, .rhs = rhs };
                            const node = try self.allocator().create(Expr);
                            node.* = .{ .binary = binary.* };
                            lhs = node;
                            continue;
                        }

                        // Not "% of" — restore and treat as postfix percent literal
                        self.lexer.cursor = old_cursor;
                        self.has_current = old_has;
                        self.current = old_current;
                        try self.advance(); // consume %
                        const percent_node = try self.allocator().create(Expr);
                        percent_node.* = .{ .percent = lhs };
                        lhs = percent_node;
                        continue;
                    }
                    // Spaced % is modulo — fall through to normal operator handling
                }
                // Implicit multiplication: expression followed by (
                if (std.mem.eql(u8, op_str, "(") and min_prec <= 4) {
                    // Allow any expression type as LHS (number, paren, binary, unary, etc.)
                    // Except when it's a function name (handled by isFunctionCall)
                    op_str = "*";
                    op_def = findOperator("*").?;
                    implicit = true;
                } else {
                    op_def = findOperator(op_str) orelse break;
                }
            } else if (tok.type == .string) {
                // Word operator aliases like "mod", "div", "mul"
                op_str = tok.data.string;
                // Implicit multiplication: number followed by pi/e constant
                const is_const = std.mem.eql(u8, op_str, "pi") or std.mem.eql(u8, op_str, "π") or
                    std.mem.eql(u8, op_str, "e");
                if (is_const and min_prec <= 4 and lhs.* == .number) {
                    op_str = "*";
                    op_def = findOperator("*").?;
                    implicit = true;
                } else if ((std.mem.eql(u8, op_str, "to") or std.mem.eql(u8, op_str, "in")) and min_prec <= 2) {
                    try self.advance(); // consume "to"
                    const target_tok = try self.peek() orelse return error.UnexpectedEndOfInput;
                    if (target_tok.type != .string) return error.UnexpectedToken;
                    var target = target_tok.data.string;
                    try self.advance();

                    // Parse compound target: unit (* or / unit)*
                    var target_buf: [256]u8 = undefined;
                    var target_len: usize = target.len;
                    @memcpy(target_buf[0..target.len], target);
                    while (true) {
                        const op_tok = try self.peak(0) orelse break;
                        if (op_tok.type != .operator) break;
                        // Handle ^ exponent: unit^2
                        if (std.mem.eql(u8, op_tok.data.operator, "^")) {
                            const exp_tok = try self.peak(1) orelse break;
                            if (exp_tok.type != .number) break;
                            if (!exp_tok.data.number.n.isInteger()) break;
                            const exp_val: i64 = @intFromFloat(exp_tok.data.number.n.value);
                            if (exp_val < 0 or exp_val > 99) break;
                            if (target_len + 3 > target_buf.len) break;
                            target_buf[target_len] = '^';
                            target_len += 1;
                            target_buf[target_len] = @intCast('0' + exp_val);
                            target_len += 1;
                            try self.advance(); // consume ^
                            try self.advance(); // consume exponent
                            continue;
                        }
                        if (!std.mem.eql(u8, op_tok.data.operator, "*") and
                            !std.mem.eql(u8, op_tok.data.operator, "/")) break;
                        const unit_tok = try self.peak(1) orelse break;
                        if (unit_tok.type != .string) break;
                        // Check if it's a valid unit
                        var valid = false;
                        if (try self.unit_db.?.findUnit(unit_tok.data.string)) |_| {
                            valid = true;
                        } else {
                            var compounds = try self.unit_db.?.findCompounds(unit_tok.data.string);
                            defer compounds.deinit(self.unit_db.?.allocator());
                            if (compounds.items.len > 0) valid = true;
                        }
                        if (!valid) break;
                        // Append operator and unit to target
                        if (target_len + 1 + unit_tok.data.string.len > target_buf.len) break;
                        target_buf[target_len] = op_tok.data.operator[0];
                        target_len += 1;
                        @memcpy(target_buf[target_len .. target_len + unit_tok.data.string.len], unit_tok.data.string);
                        target_len += unit_tok.data.string.len;
                        try self.advance(); // consume operator
                        try self.advance(); // consume unit
                    }
                    // Allocate target on heap (stack buffer would dangle)
                    target = try self.allocator().dupe(u8, target_buf[0..target_len]);

                    // Check if it's a number format conversion
                    const format_names = [_][]const u8{ "hex", "hexadecimal", "binary", "octal", "dec", "decimal" };
                    for (format_names) |fmt| {
                        if (std.mem.eql(u8, target, fmt)) {
                            const conv = try self.allocator().create(Expr.FormatConversionExpr);
                            conv.* = .{ .expr = lhs, .format = target };
                            const node = try self.allocator().create(Expr);
                            node.* = .{ .format_conversion = conv.* };
                            lhs = node;
                            break;
                        }
                    } else {
                        // Unit conversion
                        const conv = try self.allocator().create(Expr.ConversionExpr);
                        conv.* = .{ .expr = lhs, .target_unit = target };
                        const node = try self.allocator().create(Expr);
                        node.* = .{ .conversion = conv.* };
                        lhs = node;
                    }
                    continue;
                }

                op_def = findOperator(op_str) orelse break;
                // Only treat as operator if it's an alias (not the primary id)
                // Skip alias check for implicit multiplication
                if (!implicit) {
                    var is_alias = false;
                    for (op_def.aliases) |alias| {
                        if (std.mem.eql(u8, alias, op_str) and !std.mem.eql(u8, alias, op_def.id)) {
                            is_alias = true;
                            break;
                        }
                    }
                    if (!is_alias) break;
                }
            } else if (tok.type == .number and min_prec <= 4) {
                // Implicit multiplication: paren followed by number: (1+5)2
                if (lhs.* == .paren) {
                    op_str = "*";
                    op_def = findOperator("*").?;
                    implicit = true;
                } else {
                    break;
                }
            } else {
                break;
            }

            if (op_def.precedence < min_prec) break;

            if (!implicit) try self.advance();

            const next_min = if (op_def.right_associative) op_def.precedence else op_def.precedence + 1;
            const rhs = try self.parseExpression(next_min);

            const binary = try self.allocator().create(Expr.Binary);
            binary.* = .{ .op = op_def.id, .lhs = lhs, .rhs = rhs };
            const node = try self.allocator().create(Expr);
            node.* = .{ .binary = binary.* };
            lhs = node;
        }

        return lhs;
    }

    fn parseUnary(self: *Parser) ParseError!*Expr {
        const tok = try self.peek() orelse return error.UnexpectedEndOfInput;

        if (tok.type == .operator) {
            const op_str = tok.data.operator;
            if (std.mem.eql(u8, op_str, "-") or std.mem.eql(u8, op_str, "+") or std.mem.eql(u8, op_str, "!")) {
                try self.advance();
                // Peek at the next token: if it's another unary operator, recurse normally.
                // Otherwise parse at ^ precedence so ^ binds tighter than unary minus.
                var operand: *Expr = undefined;
                if (try self.peek()) |next_tok| {
                    const is_unary_next = next_tok.type == .operator and
                        (std.mem.eql(u8, next_tok.data.operator, "-") or
                         std.mem.eql(u8, next_tok.data.operator, "+") or
                         std.mem.eql(u8, next_tok.data.operator, "!"));
                    if (is_unary_next) {
                        operand = try self.parseUnary();
                    } else {
                        operand = try self.parseExpression(5);
                    }
                } else {
                    operand = try self.parseExpression(5);
                }

                const unary = try self.allocator().create(Expr.Unary);
                unary.* = .{ .op = op_str, .operand = operand };
                const node = try self.allocator().create(Expr);
                node.* = .{ .unary = unary.* };
                return node;
            }
        }

        return self.parsePrimary();
    }

    fn parsePrimary(self: *Parser) ParseError!*Expr {
        // Try to parse a datetime literal first
        if (try self.tryParseDateTimeExpr()) |dt_node| return dt_node;

        const tok = try self.peek() orelse return error.UnexpectedEndOfInput;

        switch (tok.type) {
            .number => {
                try self.advance();
                const node = try self.allocator().create(Expr);
                node.* = .{ .number = tok.data.number.n };

                // Postfix k: 150k = 150 * 1000 (check before unit, since 'k' = kelvin)
                if (try self.peak(0)) |k_tok| {
                    if (k_tok.type == .string and std.ascii.eqlIgnoreCase(k_tok.data.string, "k")) {
                        try self.advance(); // consume k
                        const thousand = try self.allocator().create(Expr);
                        thousand.* = .{ .number = value.Number.init(1000) };
                        const bin = try self.allocator().create(Expr.Binary);
                        bin.* = .{ .op = "*", .lhs = node, .rhs = thousand };
                        const bin_node = try self.allocator().create(Expr);
                        bin_node.* = .{ .binary = bin.* };
                        // After postfix k, check for unit (150k usd = 150000 usd)
                        if (self.unit_db != null) {
                            if (try self.peek()) |next_tok| {
                                if (next_tok.type == .string) {
                                    const unit_name = next_tok.data.string;
                                    var is_unit = false;
                                    if (try self.unit_db.?.findUnit(unit_name)) |_| {
                                        is_unit = true;
                                    } else {
                                        var compounds = try self.unit_db.?.findCompounds(unit_name);
                                        defer compounds.deinit(self.unit_db.?.allocator());
                                        if (compounds.items.len > 0) is_unit = true;
                                    }
                                    if (is_unit) {
                                        try self.advance();
                                        const unit_expr = try self.allocator().create(Expr.UnitExpr);
                                        unit_expr.* = .{ .expr = bin_node, .unit_name = unit_name };
                                        const unit_node = try self.allocator().create(Expr);
                                        unit_node.* = .{ .unit = unit_expr.* };
                                        return unit_node;
                                    }
                                }
                            }
                        }
                        return bin_node;
                    }
                }

                // Check if followed by a unit string (e.g. "5 km")
                if (self.unit_db != null) {
                    if (try self.peek()) |next_tok| {
                        if (next_tok.type == .string) {
                            const unit_name = next_tok.data.string;
                            var is_unit = false;
                            if (try self.unit_db.?.findUnit(unit_name)) |_| {
                                is_unit = true;
                            } else {
                                // Also check compound aliases
                                var compounds = try self.unit_db.?.findCompounds(unit_name);
                                defer compounds.deinit(self.unit_db.?.allocator());
                                if (compounds.items.len > 0) is_unit = true;
                            }
                            if (is_unit) {
                                try self.advance();
                                var full_unit_name = unit_name;
                                // Check for exponent shorthand: km2 → km^2, km3 → km^3
                                if (try self.peak(0)) |exp_tok| {
                                    if (exp_tok.type == .number and exp_tok.data.number.n.isInteger()) {
                                        const exp_val = exp_tok.data.number.n.value;
                                        if (exp_val >= 2 and exp_val <= 3) {
                                            // Check if next-next is 'k' (then it's not an exponent)
                                            var is_exp = true;
                                            if (try self.peak(1)) |next_next_tok| {
                                                if (next_next_tok.type == .string and
                                                    std.ascii.eqlIgnoreCase(next_next_tok.data.string, "k"))
                                                {
                                                    is_exp = false;
                                                }
                                            }
                                            if (is_exp) {
                                                try self.advance(); // consume exponent
                                                full_unit_name = try std.fmt.allocPrint(self.allocator(), "{s}^{d}", .{ unit_name, @as(i64, @intFromFloat(exp_val)) });
                                            }
                                        }
                                    }
                                }
                                const unit_expr = try self.allocator().create(Expr.UnitExpr);
                                unit_expr.* = .{ .expr = node, .unit_name = full_unit_name };
                                const unit_node = try self.allocator().create(Expr);
                                unit_node.* = .{ .unit = unit_expr.* };
                                return unit_node;
                            }
                        }
                    }
                }

                return node;
            },
            .string => {
                const s = tok.data.string;
                if (std.ascii.eqlIgnoreCase(s, "true")) {
                    try self.advance();
                    const node = try self.allocator().create(Expr);
                    node.* = .{ .boolean = true };
                    return node;
                }
                if (std.ascii.eqlIgnoreCase(s, "false")) {
                    try self.advance();
                    const node = try self.allocator().create(Expr);
                    node.* = .{ .boolean = false };
                    return node;
                }
                // Mathematical constants
                if (std.mem.eql(u8, s, "pi") or std.mem.eql(u8, s, "π")) {
                    try self.advance();
                    const node = try self.allocator().create(Expr);
                    node.* = .{ .number = value.Number.init(std.math.pi) };
                    // pi2 = pi * 2 — if next is not an operator and not ")", implicit multiply
                    if (try self.peek()) |next_tok| {
                        const is_op = next_tok.type == .operator or
                            (next_tok.type == .string and
                                (std.mem.eql(u8, next_tok.data.string, "to") or
                                 std.mem.eql(u8, next_tok.data.string, "in")));
                        if (!is_op and !(next_tok.type == .operator and std.mem.eql(u8, next_tok.data.operator, ")"))) {
                            const rhs = try self.parseExpression(5); // EXPONENT_PRECEDENCE
                            const bin = try self.allocator().create(Expr.Binary);
                            bin.* = .{ .op = "*", .lhs = node, .rhs = rhs };
                            const bin_node = try self.allocator().create(Expr);
                            bin_node.* = .{ .binary = bin.* };
                            return bin_node;
                        }
                    }
                    // Check for unit after constant (e.g. "pi km")
                    if (self.unit_db != null) {
                        if (try self.peek()) |next_tok| {
                            if (next_tok.type == .string) {
                                const unit_name = next_tok.data.string;
                                var is_unit = false;
                                if (try self.unit_db.?.findUnit(unit_name)) |_| {
                                    is_unit = true;
                                } else {
                                    var compounds = try self.unit_db.?.findCompounds(unit_name);
                                    defer compounds.deinit(self.unit_db.?.allocator());
                                    if (compounds.items.len > 0) is_unit = true;
                                }
                                if (is_unit) {
                                    try self.advance();
                                    const unit_expr = try self.allocator().create(Expr.UnitExpr);
                                    unit_expr.* = .{ .expr = node, .unit_name = unit_name };
                                    const unit_node = try self.allocator().create(Expr);
                                    unit_node.* = .{ .unit = unit_expr.* };
                                    return unit_node;
                                }
                            }
                        }
                    }
                    return node;
                }
                if (std.mem.eql(u8, s, "e")) {
                    try self.advance();
                    const node = try self.allocator().create(Expr);
                    node.* = .{ .number = value.Number.init(std.math.e) };
                    // e2 = e * 2
                    if (try self.peek()) |next_tok| {
                        const is_op = next_tok.type == .operator or
                            (next_tok.type == .string and
                                (std.mem.eql(u8, next_tok.data.string, "to") or
                                 std.mem.eql(u8, next_tok.data.string, "in")));
                        if (!is_op and !(next_tok.type == .operator and std.mem.eql(u8, next_tok.data.operator, ")"))) {
                            const rhs = try self.parseExpression(5);
                            const bin = try self.allocator().create(Expr.Binary);
                            bin.* = .{ .op = "*", .lhs = node, .rhs = rhs };
                            const bin_node = try self.allocator().create(Expr);
                            bin_node.* = .{ .binary = bin.* };
                            return bin_node;
                        }
                    }
                    // Check for unit after constant
                    if (self.unit_db != null) {
                        if (try self.peek()) |next_tok| {
                            if (next_tok.type == .string) {
                                const unit_name = next_tok.data.string;
                                var is_unit = false;
                                if (try self.unit_db.?.findUnit(unit_name)) |_| {
                                    is_unit = true;
                                } else {
                                    var compounds = try self.unit_db.?.findCompounds(unit_name);
                                    defer compounds.deinit(self.unit_db.?.allocator());
                                    if (compounds.items.len > 0) is_unit = true;
                                }
                                if (is_unit) {
                                    try self.advance();
                                    const unit_expr = try self.allocator().create(Expr.UnitExpr);
                                    unit_expr.* = .{ .expr = node, .unit_name = unit_name };
                                    const unit_node = try self.allocator().create(Expr);
                                    unit_node.* = .{ .unit = unit_expr.* };
                                    return unit_node;
                                }
                            }
                        }
                    }
                    return node;
                }
                // Natural language date keywords
                if (std.mem.eql(u8, s, "now")) {
                    try self.advance();
                    const node = try self.allocator().create(Expr);
                    const ts = if (self.now != 0) self.now else std.time.timestamp();
                    node.* = .{ .datetime = datetime_mod.DateTime.fromUnixSeconds(ts) };
                    return node;
                }
                if (std.mem.eql(u8, s, "today")) {
                    try self.advance();
                    const now = if (self.now != 0) self.now else std.time.timestamp();
                    const today = now - @rem(now, 86400);
                    const node = try self.allocator().create(Expr);
                    node.* = .{ .datetime = datetime_mod.DateTime.fromUnixSeconds(today) };
                    return node;
                }
                if (std.mem.eql(u8, s, "yesterday")) {
                    try self.advance();
                    const now = if (self.now != 0) self.now else std.time.timestamp();
                    const today = now - @rem(now, 86400) - 86400;
                    const node = try self.allocator().create(Expr);
                    node.* = .{ .datetime = datetime_mod.DateTime.fromUnixSeconds(today) };
                    return node;
                }
                if (std.mem.eql(u8, s, "tomorrow")) {
                    try self.advance();
                    const now = if (self.now != 0) self.now else std.time.timestamp();
                    const today = now - @rem(now, 86400) + 86400;
                    const node = try self.allocator().create(Expr);
                    node.* = .{ .datetime = datetime_mod.DateTime.fromUnixSeconds(today) };
                    return node;
                }
                if (self.isFunctionCall()) {
                    const fn_node = try self.parseFunctionCall();
                    return self.checkUnitAfter(fn_node);
                }
                // Check if this string is a unit (e.g. "km" in "pi km" or "km500")
                if (self.unit_db != null) {
                    var is_unit = false;
                    if (try self.unit_db.?.findUnit(s)) |_| {
                        is_unit = true;
                    } else {
                        var compounds = try self.unit_db.?.findCompounds(s);
                        defer compounds.deinit(self.unit_db.?.allocator());
                        if (compounds.items.len > 0) is_unit = true;
                    }
                    if (is_unit) {
                        // Check if followed by a number (front unit: km500 = 500 km)
                        if (try self.peak(1)) |next_tok| {
                            if (next_tok.type == .number) {
                                try self.advance(); // consume unit string
                                try self.advance(); // consume number
                                const num_node = try self.allocator().create(Expr);
                                num_node.* = .{ .number = next_tok.data.number.n };
                                // Check for postfix k after the number (usd150k = 150000 usd)
                                var num_value = next_tok.data.number.n;
                                if (try self.peak(0)) |k_tok| {
                                    if (k_tok.type == .string and std.ascii.eqlIgnoreCase(k_tok.data.string, "k")) {
                                        try self.advance(); // consume k
                                        num_value.value *= 1000;
                                    }
                                }
                                num_node.* = .{ .number = num_value };
                                const unit_expr = try self.allocator().create(Expr.UnitExpr);
                                unit_expr.* = .{ .expr = num_node, .unit_name = s };
                                const unit_node = try self.allocator().create(Expr);
                                unit_node.* = .{ .unit = unit_expr.* };
                                return unit_node;
                            }
                        }
                        try self.advance();
                        // Create implicit 1 with this unit
                        const num_node = try self.allocator().create(Expr);
                        num_node.* = .{ .number = value.Number.init(1) };
                        const unit_expr = try self.allocator().create(Expr.UnitExpr);
                        unit_expr.* = .{ .expr = num_node, .unit_name = s };
                        const unit_node = try self.allocator().create(Expr);
                        unit_node.* = .{ .unit = unit_expr.* };
                        return unit_node;
                    }
                }
                try self.advance();
                const node = try self.allocator().create(Expr);
                node.* = .{ .string = s };
                return node;
            },
            .string_literal => {
                try self.advance();
                const node = try self.allocator().create(Expr);
                node.* = .{ .string = tok.data.string_literal };
                return node;
            },
            .operator => {
                const op_str = tok.data.operator;
                if (std.mem.eql(u8, op_str, "(")) {
                    try self.advance();
                    const inner = try self.parseExpression(-1);
                    const close_tok = try self.peek() orelse return error.UnexpectedEndOfInput;
                    if (close_tok.type != .operator or !std.mem.eql(u8, close_tok.data.operator, ")")) {
                        return error.UnexpectedToken;
                    }
                    try self.advance();
                    const node = try self.allocator().create(Expr);
                    node.* = .{ .paren = inner };
                    return self.checkUnitAfter(node);
                }
                return error.UnexpectedToken;
            },
        }
    }

    fn checkUnitAfter(self: *Parser, node: *Expr) ParseError!*Expr {
        if (self.unit_db == null) return node;
        const next_tok = try self.peek() orelse return node;
        if (next_tok.type != .string) return node;
        const unit_name = next_tok.data.string;
        var is_unit = false;
        if (try self.unit_db.?.findUnit(unit_name)) |_| {
            is_unit = true;
        } else {
            var compounds = try self.unit_db.?.findCompounds(unit_name);
            defer compounds.deinit(self.unit_db.?.allocator());
            if (compounds.items.len > 0) is_unit = true;
        }
        if (!is_unit) return node;
        try self.advance();
        const unit_expr = try self.allocator().create(Expr.UnitExpr);
        unit_expr.* = .{ .expr = node, .unit_name = unit_name };
        const unit_node = try self.allocator().create(Expr);
        unit_node.* = .{ .unit = unit_expr.* };
        return unit_node;
    }

    fn isFunctionCall(self: *Parser) bool {
        const old_cursor = self.lexer.cursor;
        const old_has = self.has_current;
        const old_current = self.current;
        defer {
            self.lexer.cursor = old_cursor;
            self.has_current = old_has;
            self.current = old_current;
        }

        if (self.current == null or self.current.?.type != .string) return false;

        const next_tok = self.lexer.next() catch return false;
        if (next_tok == null) return false;
        if (next_tok.?.type != .operator) return false;
        return std.mem.eql(u8, next_tok.?.data.operator, "(");
    }

    fn parseFunctionCall(self: *Parser) ParseError!*Expr {
        const name_tok = (try self.peek()).?;
        const name = name_tok.data.string;
        try self.advance();

        const open_tok = try self.peek() orelse return error.UnexpectedEndOfInput;
        if (open_tok.type != .operator or !std.mem.eql(u8, open_tok.data.operator, "(")) {
            return error.UnexpectedToken;
        }
        try self.advance();

        var args: std.ArrayList(*Expr) = .empty;
        defer args.deinit(self.allocator());

        while (true) {
            const tok = try self.peek() orelse return error.UnexpectedEndOfInput;
            if (tok.type == .operator and std.mem.eql(u8, tok.data.operator, ")")) {
                try self.advance();
                break;
            }

            const arg = try self.parseExpression(-1);
            try args.append(self.allocator(), arg);

            const sep_tok = try self.peek() orelse return error.UnexpectedEndOfInput;
            if (sep_tok.type == .operator and std.mem.eql(u8, sep_tok.data.operator, ",")) {
                try self.advance();
                continue;
            }
            if (sep_tok.type == .operator and std.mem.eql(u8, sep_tok.data.operator, ")")) {
                try self.advance();
                break;
            }
            return error.UnexpectedToken;
        }

        const args_slice = try self.allocator().dupe(*Expr, args.items);
        const call = try self.allocator().create(Expr.FunctionCall);
        call.* = .{ .name = name, .args = args_slice };
        const node = try self.allocator().create(Expr);
        node.* = .{ .function_call = call.* };
        return node;
    }
};
