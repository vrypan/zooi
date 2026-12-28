const std = @import("std");
const screen_mod = @import("screen.zig");
const sys = @import("sys.zig");
const Screen = screen_mod.Screen;
const Style = screen_mod.Style;
const Size = @import("event.zig").Size;

const expect = std.testing.expect;
const expectEqual = std.testing.expectEqual;
const expectEqualStrings = std.testing.expectEqualStrings;
const gpa = std.testing.allocator;

const begin_sync = "\x1b[?2026h";
const end_sync = "\x1b[?2026l";
const draw_preamble = "\x1b[0m\x1b[H\x1b[?25l";
const preamble = begin_sync ++ draw_preamble;

/// Present writes for real, so tests aim it at /dev/null and assert against
/// `frame()`. Opened once and left open for the life of the test binary.
var null_fd: std.posix.fd_t = -1;

fn nullFd() std.posix.fd_t {
    if (null_fd < 0)
        null_fd = std.posix.openatZ(std.posix.AT.FDCWD, "/dev/null", .{ .ACCMODE = .WRONLY }, 0) catch unreachable;
    return null_fd;
}

fn testScreen(rows: u16, cols: u16) Screen {
    return Screen.init(gpa, nullFd(), .{ .rows = rows, .cols = cols });
}

fn body(s: *const Screen) []const u8 {
    return s.frame()[preamble.len..];
}

test "begin prepares a retained frame without painting cells" {
    var s = testScreen(24, 80);
    defer s.deinit();
    s.begin();
    s.move(3, 7);
    s.write("hello");
    try expectEqualStrings("", s.frame());
}

test "present wraps output in synchronized-update mode" {
    var s = testScreen(2, 20);
    defer s.deinit();
    s.begin();
    s.write("frame");
    try s.present();
    try expect(std.mem.startsWith(u8, s.frame(), begin_sync));
    try expect(std.mem.endsWith(u8, s.frame(), end_sync));
}

test "synchronized output can be disabled" {
    var s = testScreen(2, 20);
    defer s.deinit();
    s.setSynchronizedOutput(false);
    s.begin();
    s.write("frame");
    try expectEqualStrings("", s.frame());
    try s.present();
    try expect(std.mem.startsWith(u8, s.frame(), draw_preamble));
    try expect(std.mem.indexOf(u8, s.frame(), "?2026") == null);
}

test "the first frame clears once and paints only populated spans" {
    var s = testScreen(3, 20);
    defer s.deinit();
    s.begin();
    s.move(0, 2);
    s.write("label");
    s.move(0, 14);
    s.write("value");
    s.move(1, 0);
    s.write("second");
    try s.present();

    const out = body(&s);
    try expect(std.mem.startsWith(u8, out, "\x1b[2J"));
    try expect(std.mem.indexOf(u8, out, "\x1b[1;3Hlabel       value") != null);
    try expect(std.mem.indexOf(u8, out, "\x1b[2Hsecond") != null);
    // Empty row 3 was covered by the one-time clear, not repainted.
    try expect(std.mem.indexOf(u8, out, "\x1b[3") == null);
}

test "an identical second frame emits no cell updates" {
    var s = testScreen(3, 20);
    defer s.deinit();

    s.begin();
    s.move(1, 4);
    s.write("same");
    try s.present();

    s.begin();
    s.move(1, 4);
    s.write("same");
    try s.present();
    try expectEqualStrings("", s.frame());
}

test "cursor changes emit output even when cells are unchanged" {
    var s = testScreen(3, 20);
    defer s.deinit();

    s.begin();
    s.write("same");
    s.showCursor(0, 1);
    try s.present();

    // Identical cells and identical cursor -> no-op.
    s.begin();
    s.write("same");
    s.showCursor(0, 1);
    try s.present();
    try expectEqualStrings("", s.frame());

    // Moving the cursor emits an update.
    s.begin();
    s.write("same");
    s.showCursor(0, 2);
    try s.present();
    try expect(std.mem.endsWith(u8, s.frame(), "\x1b[1;3H\x1b[?25h" ++ end_sync));

    // Hiding the cursor emits an update.
    s.begin();
    s.write("same");
    try s.present();
    try expectEqualStrings(preamble ++ end_sync, s.frame());
}

test "changing cursor style damages only the old and new rows" {
    const cursor: Style = .{ .reverse = true };
    var s = testScreen(4, 30);
    defer s.deinit();

    const draw = struct {
        fn frame(screen: *Screen, selected: usize) void {
            screen.begin();
            for ([_][]const u8{ "alpha", "beta", "gamma", "delta" }, 0..) |text, row| {
                screen.move(@intCast(row), 0);
                screen.writeStyled(text, if (row == selected) cursor else .{});
            }
        }
    }.frame;

    draw(&s, 0);
    try s.present();
    draw(&s, 1);
    try s.present();

    const out = body(&s);
    try expect(std.mem.indexOf(u8, out, "\x1b[H") != null);
    try expect(std.mem.indexOf(u8, out, "\x1b[2H") != null);
    try expect(std.mem.indexOf(u8, out, "\x1b[3H") == null);
    try expect(std.mem.indexOf(u8, out, "\x1b[4H") == null);
    try expect(std.mem.indexOf(u8, out, "alpha") != null);
    try expect(std.mem.indexOf(u8, out, "beta") != null);
    try expect(std.mem.indexOf(u8, out, "gamma") == null);
    try expect(std.mem.indexOf(u8, out, "delta") == null);
}

test "shortening or removing content clears the old tail" {
    var s = testScreen(2, 20);
    defer s.deinit();

    s.begin();
    s.write("a long first value");
    s.move(1, 0);
    s.write("remove me");
    try s.present();

    s.begin();
    s.write("short");
    try s.present();
    const out = body(&s);
    try expect(std.mem.indexOf(u8, out, "\x1b[Hshort\x1b[K") != null);
    try expect(std.mem.indexOf(u8, out, "\x1b[2H\x1b[K") != null);
}

test "erasing a styled tail resets its background first" {
    var s = testScreen(2, 20);
    defer s.deinit();

    s.begin();
    s.write("old first");
    s.move(1, 0);
    s.writeStyled("colored tail", .{ .reverse = true });
    try s.present();

    s.begin();
    // Row 0 changes to a styled value, leaving reverse active immediately
    // before the removed second row is erased.
    s.writeStyled("new first", .{ .reverse = true });
    try s.present();
    const out = body(&s);
    const row_two = std.mem.indexOf(u8, out, "\x1b[2H") orelse return error.TestUnexpectedResult;
    const reset = std.mem.indexOfPos(u8, out, row_two, "\x1b[0m") orelse return error.TestUnexpectedResult;
    const erase = std.mem.indexOfPos(u8, out, row_two, "\x1b[K") orelse return error.TestUnexpectedResult;
    try expect(reset < erase);
}

test "move is 0-based and changed spans use 1-based ANSI coordinates" {
    var s = testScreen(24, 80);
    defer s.deinit();
    s.begin();
    s.move(3, 7);
    s.write("x");
    try s.present();
    try expect(std.mem.indexOf(u8, body(&s), "\x1b[4;8Hx") != null);
}

test "text is clipped to the terminal width" {
    var s = testScreen(2, 10);
    defer s.deinit();
    s.begin();
    s.write("abcdefghijklmno");
    try s.present();
    try expect(std.mem.indexOf(u8, body(&s), "abcdefghij") != null);
    try expect(std.mem.indexOf(u8, body(&s), "k") == null);
}

test "clipping counts columns rather than bytes" {
    var s = testScreen(2, 10);
    defer s.deinit();
    s.begin();
    s.write("世世世世世世");
    try s.present();
    try expect(std.mem.indexOf(u8, body(&s), "世世世世世") != null);
    try expect(std.mem.count(u8, body(&s), "世") == 5);
}

test "a wide character straddling the edge becomes a space" {
    var s = testScreen(2, 5);
    defer s.deinit();
    s.begin();
    s.write("abcd世");
    try s.present();
    try expect(std.mem.indexOf(u8, body(&s), "abcd ") != null);
    try expect(std.mem.indexOf(u8, body(&s), "世") == null);
}

test "overwriting either half of a wide cell clears the whole old glyph" {
    var s = testScreen(2, 8);
    defer s.deinit();

    s.begin();
    s.write("a世z");
    try s.present();

    s.begin();
    s.write("a世z");
    s.move(0, 2); // the continuation column of 世
    s.write("x");
    try s.present();
    const out = body(&s);
    try expect(std.mem.indexOf(u8, out, "\x1b[1;2H x") != null);
    try expect(std.mem.indexOf(u8, out, "世") == null);
}

test "combining marks are retained with their base cell" {
    var s = testScreen(2, 10);
    defer s.deinit();

    s.begin();
    s.write("cafe\u{301}");
    try s.present();
    try expect(std.mem.indexOf(u8, body(&s), "cafe\u{301}") != null);

    s.begin();
    s.write("cafe\u{301}");
    try s.present();
    try expectEqualStrings("", s.frame());
}

test "a complete emoji cluster occupies one two-column cell" {
    var s = testScreen(1, 4);
    defer s.deinit();
    s.begin();
    s.write("👩‍💻x");
    try s.present();
    try expect(std.mem.indexOf(u8, body(&s), "👩‍💻x") != null);
    try expectEqual(@as(u2, 2), s.front.items[0].columns);
    try expect(s.front.items[1].continuation);
}

test "combining marks survive a base at the right edge" {
    var s = testScreen(1, 1);
    defer s.deinit();
    s.begin();
    s.write("e\u{301}");
    try s.present();
    try expect(std.mem.indexOf(u8, body(&s), "e\u{301}") != null);
}

test "a mark in a later write still attaches to the preceding base" {
    var s = testScreen(1, 2);
    defer s.deinit();
    s.begin();
    s.write("e");
    s.write("\u{301}");
    try s.present();
    try expect(std.mem.indexOf(u8, body(&s), "e\u{301}") != null);
}

test "writes to an off-screen row produce no cells" {
    var s = testScreen(3, 80);
    defer s.deinit();
    s.begin();
    s.move(3, 0);
    s.write("invisible");
    s.clearToEndOfLine();
    s.move(1, 0);
    s.write("ok");
    try s.present();
    try expect(std.mem.indexOf(u8, body(&s), "invisible") == null);
    try expect(std.mem.indexOf(u8, body(&s), "\x1b[2Hok") != null);
}

test "fillToEndOfLine fills a complete row with explicit styled spaces" {
    const style: Style = .{ .reverse = true };
    var s = testScreen(1, 8);
    defer s.deinit();
    s.begin();
    s.fillToEndOfLine(style);
    try s.present();

    for (s.front.items) |*cell| {
        try expect(std.meta.eql(style, cell.styleValue()));
        try expectEqual(@as(usize, 1), cell.text_len);
        try expectEqualStrings(" ", cell.textSlice(s.front_text.items));
    }
}

test "fillToEndOfLine starts at the current column" {
    const style: Style = .{ .bg = .{ .ansi = 4 } };
    var s = testScreen(1, 8);
    defer s.deinit();
    s.begin();
    s.move(0, 3);
    s.fillToEndOfLine(style);
    try s.present();

    for (s.front.items[0..3]) |cell|
        try expect(cell.text_len == 0 and !cell.continuation);
    for (s.front.items[3..]) |cell| try expect(std.meta.eql(style, cell.styleValue()));
}

test "fillToEndOfLine preserves cursor and drawing style" {
    const draw_style: Style = .{ .bold = true };
    var s = testScreen(1, 8);
    defer s.deinit();
    s.begin();
    s.writeStyled("a", draw_style);
    s.move(0, 3);
    s.fillToEndOfLine(.{ .reverse = true });
    s.write("x");
    try s.present();

    const cell = &s.front.items[3];
    try expect(std.meta.eql(draw_style, cell.styleValue()));
    try expectEqualStrings("x", cell.textSlice(s.front_text.items));
}

test "fillToEndOfLine styles the last cell of a wide row" {
    const style: Style = .{ .reverse = true };
    var s = testScreen(1, 320);
    defer s.deinit();
    s.begin();
    s.move(0, 4);
    s.fillToEndOfLine(style);
    try s.present();

    const tail = s.front.items[319];
    try expect(std.meta.eql(style, tail.styleValue()));
    try expectEqual(@as(usize, 1), tail.text_len);
}

test "an identical filled frame emits no cell updates" {
    var s = testScreen(1, 20);
    defer s.deinit();
    for (0..2) |_| {
        s.begin();
        s.move(0, 2);
        s.fillToEndOfLine(.{ .reverse = true });
        try s.present();
    }
    try expectEqualStrings("", s.frame());
}

test "clearToEndOfLine restores a styled fill to true blanks" {
    var s = testScreen(1, 8);
    defer s.deinit();
    s.begin();
    s.fillToEndOfLine(.{ .reverse = true });
    try s.present();

    s.begin();
    s.move(0, 2);
    s.fillToEndOfLine(.{ .reverse = true });
    s.clearToEndOfLine();
    try s.present();
    for (s.front.items) |cell|
        try expect(cell.text_len == 0 and !cell.continuation);
}

test "fillToEndOfLine clears either half of an overlapping wide glyph" {
    for ([_]u16{ 1, 2 }) |col| {
        var s = testScreen(1, 8);
        defer s.deinit();
        s.begin();
        s.write("a世z");
        s.move(0, col);
        s.fillToEndOfLine(.{ .reverse = true });
        try s.present();

        try expect(s.front.items[1].text_len != "世".len);
        try expect(!s.front.items[1].continuation);
        try expect(!s.front.items[2].continuation);
    }
}

test "fillToEndOfLine is a no-op outside the screen" {
    var s = testScreen(2, 8);
    defer s.deinit();
    s.begin();
    s.move(2, 0);
    s.fillToEndOfLine(.{ .reverse = true });
    s.move(0, 8);
    s.fillToEndOfLine(.{ .reverse = true });
    try s.present();
    for (s.front.items) |cell|
        try expect(cell.text_len == 0 and !cell.continuation);
}

test "control and malformed bytes are dropped" {
    var s = testScreen(2, 80);
    defer s.deinit();
    s.begin();
    s.write("a\rb\nc\x00d\x1b[2Je\xfff");
    try s.present();
    try expect(std.mem.indexOf(u8, body(&s), "abcd[2Jef") != null);
}

test "identical adjacent styles emit one SGR run" {
    var s = testScreen(2, 20);
    defer s.deinit();
    s.begin();
    s.writeStyled("a", .{ .bold = true });
    s.writeStyled("b", .{ .bold = true });
    try s.present();
    const out = body(&s);
    try expect(std.mem.count(u8, out, "\x1b[0;1m") == 1);
    try expect(std.mem.indexOf(u8, out, "ab") != null);
}

test "styled space runs stay literal by default, at any length" {
    // The default path has to emit runs of arbitrary length correctly. Before
    // REP became opt-in nothing longer than five spaces could reach it.
    for ([_]u16{ 1, 31, 32, 33, 64, 65, 200 }) |run| {
        var s = Screen.init(gpa, nullFd(), .{ .rows = 1, .cols = run });
        defer s.deinit();
        s.begin();
        var i: u16 = 0;
        while (i < run) : (i += 1) s.writeStyled(" ", .{ .reverse = true });
        try s.present();
        const out = body(&s);
        try expectEqual(@as(usize, run), std.mem.count(u8, out, " "));
        try expect(std.mem.indexOf(u8, out, "b") == null);
    }
}

test "long styled space runs use REP when it is enabled" {
    var s = testScreen(2, 40);
    defer s.deinit();
    s.setRepeatSequences(true);
    s.begin();
    s.writeStyled("                    ", .{ .reverse = true });
    try s.present();
    const out = body(&s);
    try expect(std.mem.indexOf(u8, out, " \x1b[19b") != null);
    try expect(std.mem.count(u8, out, "\x1b[0;7m") == 1);
}

test "short space runs stay literal" {
    var s = testScreen(2, 20);
    defer s.deinit();
    s.begin();
    s.writeStyled("    x", .{ .reverse = true });
    try s.present();
    const out = body(&s);
    try expect(std.mem.indexOf(u8, out, "    x") != null);
    try expect(std.mem.indexOf(u8, out, "b") == null);
}

test "changed styles and all color forms are encoded" {
    var s = testScreen(2, 20);
    defer s.deinit();
    s.begin();
    s.writeStyled("a", .{ .fg = .{ .ansi = 1 } });
    s.writeStyled("b", .{ .fg = .{ .ansi = 9 } });
    s.writeStyled("c", .{ .fg = .{ .indexed = 200 } });
    s.writeStyled("d", .{ .bg = .{ .rgb = .{ .r = 1, .g = 2, .b = 3 } } });
    s.writeStyled("e", .{});
    try s.present();
    const out = body(&s);
    try expect(std.mem.indexOf(u8, out, "\x1b[0;31ma") != null);
    try expect(std.mem.indexOf(u8, out, "\x1b[0;91mb") != null);
    try expect(std.mem.indexOf(u8, out, "\x1b[0;38;5;200mc") != null);
    try expect(std.mem.indexOf(u8, out, "\x1b[0;48;2;1;2;3md") != null);
    try expect(std.mem.indexOf(u8, out, "\x1b[0me") != null);
    try expect(std.mem.indexOf(u8, out, "39") == null);
    try expect(std.mem.indexOf(u8, out, "49") == null);
}

test "showCursor positions and reveals the cursor at present time" {
    var s = testScreen(24, 80);
    defer s.deinit();
    s.begin();
    s.showCursor(2, 5);
    try s.present();
    try expect(std.mem.endsWith(u8, s.frame(), "\x1b[3;6H\x1b[?25h" ++ end_sync));
}

test "a frame without showCursor leaves the cursor hidden" {
    var s = testScreen(24, 80);
    defer s.deinit();
    s.begin();
    s.write("x");
    try s.present();
    try expect(std.mem.indexOf(u8, body(&s), "\x1b[?25h") == null);
}

test "an off-screen cursor request is ignored" {
    var s = testScreen(5, 5);
    defer s.deinit();
    s.begin();
    s.showCursor(99, 99);
    try s.present();
    try expect(std.mem.indexOf(u8, body(&s), "\x1b[?25h") == null);
}

test "resize invalidates coordinates and repaints from a clear screen" {
    var s = testScreen(2, 10);
    defer s.deinit();
    s.begin();
    s.write("before");
    try s.present();

    s.size = .{ .rows = 3, .cols = 12 };
    s.begin();
    s.write("after");
    try s.present();
    try expect(std.mem.startsWith(u8, body(&s), "\x1b[2J"));
    try expect(std.mem.indexOf(u8, body(&s), "after") != null);
}

test "degenerate sizes accept a complete render" {
    for ([_]Size{ .{ .rows = 0, .cols = 0 }, .{ .rows = 1, .cols = 1 } }) |sz| {
        var s = Screen.init(gpa, nullFd(), sz);
        defer s.deinit();
        s.begin();
        s.move(0, 0);
        s.write("hello");
        s.writeStyled("world", .{ .bold = true });
        s.clearToEndOfLine();
        s.showCursor(0, 0);
        try s.present();
    }
}

test "steady-state frames reuse grid, text, and output allocations" {
    var s = testScreen(24, 80);
    defer s.deinit();

    s.begin();
    s.move(0, 0);
    s.write("hello");
    try s.present();

    // The second frame allocates the other half of the double buffer.
    s.begin();
    s.move(0, 0);
    s.write("hello");
    try s.present();
    const capacities = .{
        s.buf.capacity,
        s.front.capacity,
        s.back.capacity,
        s.front_text.capacity,
        s.back_text.capacity,
    };

    s.begin();
    s.move(0, 0);
    s.write("hello");
    try s.present();
    try expectEqual(capacities[0], s.buf.capacity);
    try expectEqual(capacities[1], s.front.capacity);
    try expectEqual(capacities[2], s.back.capacity);
    try expectEqual(capacities[3], s.front_text.capacity);
    try expectEqual(capacities[4], s.back_text.capacity);
}

test "an allocation failure latches and surfaces at present" {
    var failing = std.testing.FailingAllocator.init(gpa, .{ .fail_index = 0 });
    var s = Screen.init(failing.allocator(), nullFd(), .{ .rows = 24, .cols = 80 });
    defer s.deinit();

    s.begin();
    s.write("hello");
    s.writeStyled("world", .{ .bold = true });
    s.clearToEndOfLine();
    try std.testing.expectError(error.OutOfMemory, s.present());
}

test "a failed present gives up the diff baseline instead of corrupting it" {
    // A failed write leaves the terminal showing neither the old frame nor the
    // whole new one. Diffing the next frame against a grid the terminal never
    // reached would corrupt every frame after it, so the baseline is dropped
    // and the next present repaints in full.
    const p = try sys.selfPipe();
    defer sys.close(p[1]);

    var s = Screen.init(gpa, p[1], .{ .rows = 1, .cols = 8 });
    defer s.deinit();

    s.begin();
    s.write("hi");
    try s.present();
    try expect(s.front_valid);

    // With no reader left, the next write fails outright.
    sys.close(p[0]);
    s.begin();
    s.write("bye");
    try std.testing.expectError(error.WriteFailed, s.present());
    try expect(!s.front_valid);
}

test "a size change part-way through a frame does not reach the frame's grid" {
    // What `Ui` does when an application calls `pollEvent` between `begin` and
    // `present`: the field the grid was sized from changes under the frame.
    var s = testScreen(4, 10);
    defer s.deinit();
    s.begin();
    s.size = .{ .rows = 40, .cols = 100 };

    // Inside the frame that began, so it lands where it was aimed.
    s.move(3, 0);
    s.write("kept");
    // Outside it, so it is clipped rather than written past the allocation.
    s.move(30, 0);
    s.write("beyond");
    s.move(3, 40);
    s.write("beyond");

    try s.present();
    try expectEqual(Size{ .rows = 4, .cols = 10 }, s.front_size);
    try expect(std.mem.indexOf(u8, body(&s), "kept") != null);
    try expect(std.mem.indexOf(u8, body(&s), "beyond") == null);
}

test "the frame after a mid-frame size change picks up the new size" {
    var s = testScreen(4, 10);
    defer s.deinit();
    s.begin();
    s.size = .{ .rows = 2, .cols = 20 };
    try s.present();
    try expectEqual(Size{ .rows = 4, .cols = 10 }, s.front_size);

    s.begin();
    s.move(1, 15);
    s.write("wide");
    try s.present();
    try expectEqual(Size{ .rows = 2, .cols = 20 }, s.front_size);
    try expect(std.mem.startsWith(u8, body(&s), "\x1b[2J"));
    try expect(std.mem.indexOf(u8, body(&s), "wide") != null);
}

test "combining marks on one cell are capped rather than retained in full" {
    var s = testScreen(1, 4);
    defer s.deinit();

    var text: std.ArrayList(u8) = .empty;
    defer text.deinit(gpa);
    try text.appendSlice(gpa, "a");
    for (0..10_000) |_| try text.appendSlice(gpa, "\u{0301}");

    s.begin();
    s.write(text.items);
    try s.present();

    // The base glyph and some of its marks survive; the rest is dropped, so
    // neither the arena nor the bytes sent to the terminal track the input.
    const cell = s.front.items[0];
    try expect(cell.text_len > 1);
    try expect(cell.text_len <= 32);
    try expect(s.front_text.items.len <= 32);
    try expect(s.frame().len < 256);
    try expect(std.mem.startsWith(u8, s.front_text.items, "a\u{0301}"));
}

test "a combining mark still attaches when the cell has room" {
    var s = testScreen(1, 4);
    defer s.deinit();
    s.begin();
    s.write("e\u{0301}");
    try s.present();
    try expectEqualStrings("e\u{0301}", s.front.items[0].textSlice(s.front_text.items));
}

test "a write that lands off-screen still records its style" {
    var s = testScreen(1, 4);
    defer s.deinit();
    s.begin();
    // Clipped away entirely, so nothing is drawn — but the application did ask
    // for this style, and the bare `write` below is entitled to it.
    s.move(0, 10);
    s.writeStyled("ignored", .{ .bold = true });
    s.move(0, 0);
    s.write("ab");
    try s.present();
    try expectEqual(Style{ .bold = true }, s.front.items[0].styleValue());
}

test "C1 control characters are not attached to the previous cell" {
    var s = testScreen(1, 8);
    defer s.deinit();
    s.begin();
    s.write("a\u{009b}31m");
    try s.present();
    const cell = &s.front.items[0];
    try expectEqualStrings("a", cell.textSlice(s.front_text.items));
    try expect(std.mem.indexOf(u8, body(&s), "\u{009b}") == null);
}

test "small clusters stay inline and promote to the arena when marks overflow" {
    var s = testScreen(1, 8);
    defer s.deinit();
    s.begin();
    s.write("a世");
    try s.present();
    try expectEqual(@as(usize, 0), s.front_text.items.len);

    s.begin();
    s.write("e");
    s.write("\u{0301}");
    try s.present();
    try expectEqual(@as(usize, 0), s.front_text.items.len);
    try expectEqualStrings("e\u{0301}", s.front.items[0].textSlice(s.front_text.items));

    s.begin();
    s.write("e");
    s.write("\u{0301}");
    s.write("\u{0302}");
    try s.present();
    try expectEqual(@as(usize, 5), s.front_text.items.len);
    try expectEqualStrings("e\u{0301}\u{0302}", s.front.items[0].textSlice(s.front_text.items));
}
