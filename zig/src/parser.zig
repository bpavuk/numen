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

    pub fn init(backing_allocator: std.mem.Allocator, input: []const u8) Parser {
        var parser = Parser{
            .arena = std.heap.ArenaAllocator.init(backing_allocator),
            .lexer = undefined,
        };
        parser.lexer = lexer_mod.Lexer.init(parser.arena.allocator(), input);
        return parser;
    }

    pub fn initWithUnits(backing_allocator: std.mem.Allocator, input: []const u8, unit_db: *unit_mod.UnitDatabase) Parser {
        var parser = Parser{
            .arena = std.heap.ArenaAllocator.init(backing_allocator),
            .lexer = undefined,
            .unit_db = unit_db,
        };
        parser.lexer = lexer_mod.Lexer.init(parser.arena.allocator(), input);
        return parser;
    }

    pub fn deinit(self: *Parser) void {
        self.arena.deinit();
    }

    pub fn parse(self: *Parser) ParseError!*Expr {
        // Try to parse the entire input as a datetime literal first
        const input = self.lexer.data;
        if (try self.tryParseDateTime(input)) |dt| {
            const node = try self.allocator().create(Expr);
            node.* = .{ .datetime = dt };
            return node;
        }
        return self.parseExpression(-1);
    }

    fn tryParseDateTime(self: *Parser, input: []const u8) ParseError!?datetime_mod.DateTime {
        // Quick check: does it look like an ISO date? YYYY-MM-DD...
        if (input.len < 10) return null;
        if (input[4] != '-' or input[7] != '-') return null;
        if (!std.ascii.isDigit(input[0]) or !std.ascii.isDigit(input[1]) or
            !std.ascii.isDigit(input[2]) or !std.ascii.isDigit(input[3])) return null;

        const dt = datetime_mod.DateTime.parse(self.arena.allocator(), input) catch return null;
        return dt;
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
                // Check for "to" conversion operator (precedence 2, between * and comparison)
                if (std.mem.eql(u8, op_str, "to") and min_prec <= 2) {
                    try self.advance(); // consume "to"
                    const target_tok = try self.peek() orelse return error.UnexpectedEndOfInput;
                    if (target_tok.type != .string) return error.UnexpectedToken;
                    const target = target_tok.data.string;
                    try self.advance();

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
                var is_alias = false;
                for (op_def.aliases) |alias| {
                    if (std.mem.eql(u8, alias, op_str) and !std.mem.eql(u8, alias, op_def.id)) {
                        is_alias = true;
                        break;
                    }
                }
                if (!is_alias) break;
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
        const tok = try self.peek() orelse return error.UnexpectedEndOfInput;

        switch (tok.type) {
            .number => {
                try self.advance();
                const node = try self.allocator().create(Expr);
                node.* = .{ .number = tok.data.number.n };

                // Check if followed by a unit string (e.g. "5 km")
                if (self.unit_db != null) {
                    if (try self.peek()) |next_tok| {
                        if (next_tok.type == .string) {
                            const unit_name = next_tok.data.string;
                            if (try self.unit_db.?.findUnit(unit_name)) |_| {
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
                    return node;
                }
                if (std.mem.eql(u8, s, "e")) {
                    try self.advance();
                    const node = try self.allocator().create(Expr);
                    node.* = .{ .number = value.Number.init(std.math.e) };
                    return node;
                }
                // Natural language date keywords
                if (std.mem.eql(u8, s, "now")) {
                    try self.advance();
                    const node = try self.allocator().create(Expr);
                    node.* = .{ .datetime = datetime_mod.DateTime.now() };
                    return node;
                }
                if (std.mem.eql(u8, s, "today")) {
                    try self.advance();
                    const now = std.time.timestamp();
                    const today = now - @rem(now, 86400);
                    const node = try self.allocator().create(Expr);
                    node.* = .{ .datetime = datetime_mod.DateTime.fromUnixSeconds(today) };
                    return node;
                }
                if (std.mem.eql(u8, s, "yesterday")) {
                    try self.advance();
                    const now = std.time.timestamp();
                    const today = now - @rem(now, 86400) - 86400;
                    const node = try self.allocator().create(Expr);
                    node.* = .{ .datetime = datetime_mod.DateTime.fromUnixSeconds(today) };
                    return node;
                }
                if (std.mem.eql(u8, s, "tomorrow")) {
                    try self.advance();
                    const now = std.time.timestamp();
                    const today = now - @rem(now, 86400) + 86400;
                    const node = try self.allocator().create(Expr);
                    node.* = .{ .datetime = datetime_mod.DateTime.fromUnixSeconds(today) };
                    return node;
                }
                if (self.isFunctionCall()) {
                    return self.parseFunctionCall();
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
                    return node;
                }
                return error.UnexpectedToken;
            },
        }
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
