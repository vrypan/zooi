//! Allocation-free grapheme-safe terminal wrapping.
const std = @import("std");
const unicode = @import("zunic");

pub const Mode = enum { cell, word };
pub const Kind = enum { text, replacement };
pub const Fragment = struct {
    start: usize,
    end: usize,
    columns: usize,
    kind: Kind,
};

pub const Error = error{ZeroColumns};

pub fn iterator(text: []const u8, columns: usize, mode: Mode) Error!Iterator {
    if (columns == 0) return error.ZeroColumns;
    return switch (mode) {
        .cell => .{
            .text = text,
            .columns = columns,
            .state = .{ .cell = .{} },
        },
        .word => .{
            .text = text,
            .columns = columns,
            .state = .{
                .word = .{
                    .inner = (unicode.text(text).wrap(.{
                        .max_columns = columns,
                        .overflow = .grapheme,
                    }) catch unreachable).iterator(),
                },
            },
        },
    };
}

pub const Iterator = struct {
    text: []const u8,
    columns: usize,
    state: union(Mode) {
        cell: CellState,
        word: WordState,
    },

    const CellState = struct {
        pos: usize = 0,
        emitted_empty_input: bool = false,
        final_empty: bool = false,
    };

    const WordState = struct {
        inner: @TypeOf(@as(unicode.Wrapped, undefined).iterator()),
        emitted_any: bool = false,
        last_end: usize = 0,
        done: bool = false,
    };

    pub fn next(self: *Iterator) ?Fragment {
        return switch (self.state) {
            .cell => |*cell| self.nextCell(cell),
            .word => |*word| self.nextWord(word),
        };
    }

    fn nextWord(self: *Iterator, word: *WordState) ?Fragment {
        if (word.done) return null;
        if (word.inner.next()) |line| {
            word.emitted_any = true;
            word.last_end = line.end.value;
            var start = line.start.value;
            const end = line.end.value;
            const columns = line.columns.value;
            if (columns > self.columns) {
                return .{ .start = start, .end = end, .columns = 1, .kind = .replacement };
            }
            // Never expose leading orphan zero-width marks: a separate
            // Screen.write could otherwise attach them to a preceding cell.
            if (start < end and (self.text[start] < 0x20 or self.text[start] >= 0x7f)) {
                start = skipLeadingZeroWidth(self.text, start, end);
            }
            return .{ .start = start, .end = end, .columns = columns, .kind = .text };
        }
        word.done = true;
        if (!word.emitted_any or word.last_end < self.text.len) {
            return .{ .start = self.text.len, .end = self.text.len, .columns = 0, .kind = .text };
        }
        return null;
    }

    fn nextCell(self: *Iterator, cell: *CellState) ?Fragment {
        if (cell.pos >= self.text.len) {
            if (cell.final_empty or (!cell.emitted_empty_input and self.text.len == 0)) {
                cell.final_empty = false;
                cell.emitted_empty_input = true;
                return .{ .start = self.text.len, .end = self.text.len, .columns = 0, .kind = .text };
            }
            return null;
        }

        var clusters = unicode.text(self.text[cell.pos..]).graphemes().measured().iterator();
        const line_start = cell.pos;
        var start = line_start;
        var end = line_start;
        var used: usize = 0;

        while (clusters.next()) |relative| {
            const span = .{ .start = line_start + relative.start.value, .end = line_start + relative.end.value };
            const bytes = self.text[span.start..span.end];
            if (isMandatoryBreak(bytes)) {
                cell.pos = span.end;
                cell.final_empty = cell.pos == self.text.len;
                if (used == 0) {
                    return .{ .start = start, .end = start, .columns = 0, .kind = .text };
                }
                return .{ .start = start, .end = end, .columns = used, .kind = .text };
            }

            const cluster_columns: usize = relative.columns;
            if (cluster_columns == 0) {
                // Never expose leading orphan marks: a separate Screen.write
                // could otherwise attach them to a caller's preceding cell.
                if (used == 0) start = span.end;
                end = span.end;
                cell.pos = span.end;
                continue;
            }
            if (used + cluster_columns > self.columns) {
                if (used == 0) {
                    cell.pos = span.end;
                    return .{ .start = span.start, .end = span.end, .columns = 1, .kind = .replacement };
                }
                cell.pos = end;
                return .{ .start = start, .end = end, .columns = used, .kind = .text };
            }

            used += cluster_columns;
            end = span.end;
            cell.pos = span.end;
        }

        cell.pos = self.text.len;
        return .{ .start = start, .end = end, .columns = used, .kind = .text };
    }
};

fn skipLeadingZeroWidth(text: []const u8, start: usize, end: usize) usize {
    var pos = start;
    var clusters = unicode.text(text[start..end]).graphemes().measured().iterator();
    while (clusters.next()) |span| {
        if (span.columns != 0) break;
        pos = start + span.end.value;
    }
    return pos;
}

fn isMandatoryBreak(bytes: []const u8) bool {
    return std.mem.eql(u8, bytes, "\n") or
        std.mem.eql(u8, bytes, "\r") or
        std.mem.eql(u8, bytes, "\r\n") or
        std.mem.eql(u8, bytes, "\xc2\x85") or // NEL
        std.mem.eql(u8, bytes, "\xe2\x80\xa8") or // LS
        std.mem.eql(u8, bytes, "\xe2\x80\xa9"); // PS
}
