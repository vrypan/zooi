//! Repeatable workloads using the public API. Rendering writes to /dev/null:
//! timings include frame construction, retained diffing and the output syscall,
//! but exclude terminal emulator work. Allocation and warmup are outside timing.
const std = @import("std");
const builtin = @import("builtin");
const zooi = @import("zooi");

const samples = 7;
const Counts = struct {
    bytes: u64 = 0,
    lines: u64 = 0,
    checksum: u64 = 0,

    fn add(self: *Counts, other: Counts) void {
        self.bytes += other.bytes;
        self.lines += other.lines;
        self.checksum +%= other.checksum;
    }
};

const Result = struct {
    median_ns: f64,
    min_ns: f64,
    counts: Counts,
};

fn measure(io: std.Io, iterations: usize, sample_count: usize, workload: anytype) !Result {
    // Warm both retained grids, arenas and code paths before taking samples.
    for (0..16) |_| std.mem.doNotOptimizeAway(try workload.run());
    var times: [samples]u64 = undefined;
    var totals: Counts = .{};
    for (times[0..sample_count]) |*time| {
        var counts: Counts = .{};
        const start = std.Io.Clock.Timestamp.now(io, .awake);
        for (0..iterations) |_| counts.add(try workload.run());
        std.mem.doNotOptimizeAway(counts);
        const elapsed = start.durationTo(std.Io.Clock.Timestamp.now(io, .awake)).raw.toNanoseconds();
        time.* = @intCast(elapsed);
        totals.add(counts);
    }
    std.mem.sort(u64, times[0..sample_count], {}, std.sort.asc(u64));
    const denominator: f64 = @floatFromInt(iterations);
    return .{
        .median_ns = @as(f64, @floatFromInt(times[sample_count / 2])) / denominator,
        .min_ns = @as(f64, @floatFromInt(times[0])) / denominator,
        .counts = totals,
    };
}

const FrameKind = enum { full_ascii, full_unicode, unchanged, selection };

const Frames = struct {
    screen: zooi.Screen,
    kind: FrameKind,
    text: [2][]const u8,
    sequence: usize = 0,

    fn run(self: *Frames) !Counts {
        const alternate = self.sequence % 2;
        const text = self.text[
            switch (self.kind) {
                .full_ascii, .full_unicode => alternate,
                .unchanged, .selection => 0,
            }
        ];
        self.screen.begin();
        for (0..self.screen.size.rows) |row| {
            self.screen.move(@intCast(row), 0);
            self.screen.writeStyled(text, if (self.kind == .selection and row == alternate)
                .{ .reverse = true }
            else
                .{});
        }
        try self.screen.present();
        self.sequence +%= 1;
        const frame = self.screen.frame();
        return .{ .bytes = frame.len, .checksum = frame.len };
    }
};

fn frameText(gpa: std.mem.Allocator, cols: usize, unicode: bool, alternate: bool) ![]u8 {
    const seed: []const u8 = if (unicode)
        (if (alternate) "界" else "世")
    else
        (if (alternate) "b" else "a");
    const repetitions = if (unicode) cols / 2 else cols;
    const text = try gpa.alloc(u8, repetitions * seed.len);
    for (0..repetitions) |i| @memcpy(text[i * seed.len ..][0..seed.len], seed);
    return text;
}

const Wrap = struct {
    text: []const u8,
    mode: zooi.wrap.Mode,

    fn run(self: *const Wrap) !Counts {
        return self.collect(false);
    }

    fn collect(self: *const Wrap, comptime validate: bool) !Counts {
        // Keep the input opaque to the optimizer across repetitions.
        std.mem.doNotOptimizeAway(self.text);
        var iterator = try zooi.wrap.iterator(self.text, 80, self.mode);
        var counts: Counts = .{};
        var previous_end: usize = 0;
        while (iterator.next()) |fragment| {
            if (validate and (fragment.start < previous_end or fragment.end < fragment.start or
                fragment.end > self.text.len or fragment.columns > 80))
                return error.InvalidWrap;
            previous_end = fragment.end;
            counts.lines += 1;
            counts.checksum +%= fragment.start + fragment.end + fragment.columns + @backingInt(fragment.kind);
        }
        if (validate and (previous_end != self.text.len or counts.lines == 0)) return error.IncompleteWrap;
        return counts;
    }
};

const TuiListKind = enum { scroll_burst, resize };

/// Realistic sparse TUI list screen (header, styled rows with mixed ANSI/RGB
/// colors, `fillToEndOfLine` selection highlight, and footer). `scroll_burst`
/// simulates a 64-event `Viewport` burst coalesced into one retained frame;
/// `resize` alternates terminal width each frame to measure full repaints.
const TuiList = struct {
    screen: zooi.Screen,
    base_size: zooi.Size,
    kind: TuiListKind,
    items: []const []const u8,
    viewport: zooi.Viewport = .{},
    sequence: usize = 0,

    const header_style: zooi.Style = .{ .bold = true, .fg = .{ .ansi = 6 } };
    const selected_style: zooi.Style = .{ .reverse = true, .bold = true };
    const badge_ok: zooi.Style = .{ .fg = .{ .ansi = 2 } };
    const badge_err: zooi.Style = .{ .fg = .{ .rgb = .{ .r = 235, .g = 90, .b = 80 } }, .bold = true };
    const footer_style: zooi.Style = .{ .dim = true };

    fn run(self: *TuiList) !Counts {
        switch (self.kind) {
            .scroll_burst => {
                const visible: usize = self.base_size.rows -| 2;
                // Coalesce a 64-event navigation burst before rendering once.
                const step: isize = if ((self.sequence / 16) % 2 == 0) 1 else -1;
                for (0..64) |_| self.viewport.move(step, self.items.len, visible);
            },
            .resize => {
                const narrow = (self.sequence % 2) == 1;
                self.screen.size = .{
                    .rows = self.base_size.rows,
                    .cols = if (narrow) self.base_size.cols -| 8 else self.base_size.cols,
                };
            },
        }
        self.screen.begin();
        const rows = self.screen.size.rows;
        const body_rows: usize = rows -| 2;

        self.screen.move(0, 0);
        self.screen.writeStyled(" zooi-journal  1000 entries", header_style);
        self.screen.fillToEndOfLine(header_style);

        const range = self.viewport.visibleRange(self.items.len, body_rows);
        for (range.start..range.end, 0..) |idx, offset| {
            const row: u16 = @intCast(offset + 1);
            self.screen.move(row, 0);
            if (idx == self.viewport.cursor) {
                self.screen.writeStyled("> ", selected_style);
                self.screen.writeStyled(self.items[idx], selected_style);
                self.screen.fillToEndOfLine(selected_style);
            } else {
                self.screen.write("  ");
                self.screen.writeStyled(if (idx % 7 == 0) "ERR " else "OK  ", if (idx % 7 == 0) badge_err else badge_ok);
                self.screen.writeStyled(self.items[idx], .{});
            }
        }

        if (rows >= 2) {
            self.screen.move(rows - 1, 0);
            self.screen.writeStyled(" j/k move  PgUp/PgDn page  Enter inspect  q quit", footer_style);
        }

        try self.screen.present();
        self.sequence +%= 1;
        const frame = self.screen.frame();
        return .{ .bytes = frame.len, .checksum = frame.len +% self.viewport.cursor };
    }
};

const WrappedListKind = enum { scroll, resize };

/// End-to-end variable-height wrapped list: 500 mixed ASCII/CJK/emoji items,
/// `wrap.iterator` (.word), `RowIndex`, `VariableViewport`, and `Screen`.
/// `scroll` reuses cached fragments and `RowIndex` across cursor moves;
/// `resize` re-wraps every item and rebuilds `RowIndex` on width changes.
const WrappedList = struct {
    gpa: std.mem.Allocator,
    screen: zooi.Screen,
    base_size: zooi.Size,
    kind: WrappedListKind,
    items: []const []const u8,
    fragments: std.ArrayList(zooi.wrap.Fragment) = .empty,
    heights: []usize,
    offsets: []usize,
    index: zooi.RowIndex = undefined,
    viewport: zooi.VariableViewport = .{},
    sequence: usize = 0,

    const header_style: zooi.Style = .{ .bold = true, .fg = .{ .ansi = 4 } };
    const selected_style: zooi.Style = .{ .reverse = true };
    const footer_style: zooi.Style = .{ .dim = true };

    fn init(
        gpa: std.mem.Allocator,
        fd: std.posix.fd_t,
        size: zooi.Size,
        kind: WrappedListKind,
        items: []const []const u8,
    ) !WrappedList {
        const heights = try gpa.alloc(usize, items.len);
        errdefer gpa.free(heights);
        const offsets = try gpa.alloc(usize, items.len + 1);
        errdefer gpa.free(offsets);
        var self: WrappedList = .{
            .gpa = gpa,
            .screen = zooi.Screen.init(gpa, fd, size),
            .base_size = size,
            .kind = kind,
            .items = items,
            .heights = heights,
            .offsets = offsets,
        };
        try self.relayout(size.cols -| 2);
        return self;
    }

    fn deinit(self: *WrappedList) void {
        self.screen.deinit();
        self.fragments.deinit(self.gpa);
        self.gpa.free(self.heights);
        self.gpa.free(self.offsets);
    }

    fn relayout(self: *WrappedList, content_cols: usize) !void {
        const cols = @max(content_cols, 1);
        self.fragments.clearRetainingCapacity();
        for (self.items, 0..) |item, i| {
            var it = try zooi.wrap.iterator(item, cols, .word);
            var count: usize = 0;
            while (it.next()) |fragment| {
                try self.fragments.append(self.gpa, fragment);
                count += 1;
            }
            self.heights[i] = count;
        }
        self.index = try zooi.RowIndex.build(self.heights, self.offsets);
    }

    fn run(self: *WrappedList) !Counts {
        const rows = self.base_size.rows;
        const body_rows: usize = rows -| 2;

        switch (self.kind) {
            .scroll => {
                const step: isize = if ((self.sequence / 64) % 2 == 0) 1 else -1;
                self.viewport.moveRows(step, self.index, body_rows);
            },
            .resize => {
                const narrow = (self.sequence % 2) == 1;
                const new_cols = if (narrow) self.base_size.cols -| 8 else self.base_size.cols;
                self.screen.size = .{ .rows = rows, .cols = new_cols };
                try self.relayout(new_cols -| 2);
                self.viewport.normalize(self.index, body_rows);
            },
        }

        self.screen.begin();
        self.screen.move(0, 0);
        self.screen.writeStyled(" wrapped-list  500 mixed entries", header_style);
        self.screen.fillToEndOfLine(header_style);

        var visible = self.viewport.visibleItems(self.index, body_rows);
        while (visible.next()) |vis| {
            const item_rows = self.index.itemRows(vis.item).?;
            const item_text = self.items[vis.item];
            for (0..vis.row_count) |r| {
                const row_in_item = vis.first_row + r;
                const frag = self.fragments.items[item_rows.start + row_in_item];
                const screen_row: u16 = @intCast(vis.screen_row + r + 1);
                const focused = vis.item == self.viewport.cursor and row_in_item == self.viewport.row_in_item;
                self.screen.move(screen_row, 0);
                if (focused) {
                    self.screen.writeStyled("> ", selected_style);
                    if (frag.kind == .replacement) {
                        self.screen.writeStyled("?", selected_style);
                    } else {
                        self.screen.writeStyled(item_text[frag.start..frag.end], selected_style);
                    }
                    self.screen.fillToEndOfLine(selected_style);
                } else {
                    self.screen.write(if (row_in_item == 0) "- " else "  ");
                    if (frag.kind == .replacement) {
                        self.screen.writeStyled("?", .{});
                    } else {
                        self.screen.writeStyled(item_text[frag.start..frag.end], .{});
                    }
                }
            }
        }

        if (rows >= 2) {
            self.screen.move(rows - 1, 0);
            self.screen.writeStyled(" ↑↓ row  PgUp/PgDn page  q quit", footer_style);
        }

        try self.screen.present();
        self.sequence +%= 1;
        const frame = self.screen.frame();
        return .{
            .bytes = frame.len,
            .lines = self.index.totalRows(),
            .checksum = frame.len +% self.viewport.cursor +% self.viewport.row_in_item,
        };
    }
};

fn buildListItems(gpa: std.mem.Allocator, count: usize) ![][]u8 {
    const templates = [_][]const u8{
        "12:04:01 git status --short --branch (clean working tree)",
        "12:04:02 zig build test -Doptimize=ReleaseSafe --summary all",
        "12:04:03 GET /api/v1/sessions/9f82a1 200 OK 4.2ms (cache hit)",
        "12:04:04 WARN retry worker-3 timeout connecting to replica-02",
        "12:04:05 cafe\u{301} sync 日本語のログ出力 completed in 11ms 👩‍💻",
        "12:04:06 deploy release v0.4.0 -> production cluster eu-central-1",
        "12:04:07 ERR disk usage 91% on /var/lib/journal/segments",
    };
    const items = try gpa.alloc([]u8, count);
    for (0..count) |i| {
        const tmpl = templates[i % templates.len];
        items[i] = try std.fmt.allocPrint(gpa, "#{d:0>4} {s}", .{ i, tmpl });
    }
    return items;
}

fn buildWrappedItems(gpa: std.mem.Allocator, count: usize) ![][]u8 {
    const templates = [_][]const u8{
        "2026-10-05T12:04:01Z INFO scheduler: dispatched batch of 48 pending jobs across 6 worker lanes without exceeding the configured latency budget",
        "2026-10-05T12:04:02Z WARN storage: compaction of segment 000492 took 142ms because concurrent readers held snapshots on three older manifests",
        "2026-10-05T12:04:03Z INFO i18n: 中文测试 日本語の文章 한국어 텍스트 mixed with ASCII identifiers and cafe\u{301} 👩‍💻 🇬🇷 status flags",
        "2026-10-05T12:04:04Z ERR transport: connection reset by peer while streaming frame delta to terminal session; retrying with clean full repaint",
        "2026-10-05T12:04:05Z INFO audit: verified 128 signed commits and checked dependency hashes against build.zig.zon without errors",
    };
    const items = try gpa.alloc([]u8, count);
    for (0..count) |i| {
        const tmpl = templates[i % templates.len];
        items[i] = try std.fmt.allocPrint(gpa, "[{d:0>3}] {s}", .{ i, tmpl });
    }
    return items;
}

pub fn main(init: std.process.Init) !void {
    const io = init.io;
    const gpa = init.arena.allocator();
    const args = try init.minimal.args.toSlice(gpa);
    var smoke = false;
    for (args[1..]) |arg| {
        if (std.mem.eql(u8, arg, "--smoke")) {
            smoke = true;
        } else if (std.mem.eql(u8, arg, "--help")) {
            var buffer: [512]u8 = undefined;
            var writer = std.Io.File.stdout().writer(io, &buffer);
            try writer.interface.writeAll("Usage: zig build benchmark -Doptimize=ReleaseFast -- [--smoke]\n");
            try writer.interface.flush();
            return;
        } else return error.UnknownArgument;
    }
    const sample_count: usize = if (smoke) 3 else samples;
    const frame_iterations: usize = if (smoke) 10 else 1000;
    const wrap_iterations: usize = if (smoke) 2 else 100;
    const app_iterations: usize = if (smoke) 5 else 200;
    const relayout_iterations: usize = if (smoke) 2 else 20;
    var output_buffer: [4096]u8 = undefined;
    var writer = std.Io.File.stdout().writer(io, &output_buffer);
    const output = &writer.interface;
    try output.print("zooi-benchmark zig={s} mode={s} target={s}-{s} samples={d} smoke={}\n", .{
        builtin.zig_version_string, @tagName(builtin.mode), @tagName(builtin.cpu.arch), @tagName(builtin.os.tag), sample_count, smoke,
    });
    try output.print("Frames: {d} iterations/sample, warmed buffers, output=/dev/null\n", .{frame_iterations});
    try output.writeAll("case                  rows x cols    median us/frame    min us/frame    bytes/frame\n");
    const sink = try std.Io.Dir.openFileAbsolute(io, "/dev/null", .{ .mode = .write_only });
    defer sink.close(io);
    for ([_]zooi.Size{ .{ .rows = 24, .cols = 80 }, .{ .rows = 60, .cols = 200 } }) |size| {
        var full_bytes: f64 = 0;
        for (std.enums.values(FrameKind)) |kind| {
            const text_a = try frameText(gpa, size.cols, kind == .full_unicode, false);
            defer gpa.free(text_a);
            const text_b = try frameText(gpa, size.cols, kind == .full_unicode, true);
            defer gpa.free(text_b);
            var frames: Frames = .{
                .screen = zooi.Screen.init(gpa, sink.handle, size),
                .kind = kind,
                .text = .{ text_a, text_b },
            };
            defer frames.screen.deinit();
            const result = try measure(io, frame_iterations, sample_count, &frames);
            const bytes = @as(f64, @floatFromInt(result.counts.bytes)) /
                @as(f64, @floatFromInt(frame_iterations * sample_count));
            if (kind == .full_ascii) full_bytes = bytes;
            if ((kind == .unchanged or kind == .selection) and bytes >= full_bytes)
                return error.RetainedDiffNotSmaller;
            try output.print("{s: <21} {d: >3} x {d: <4} {d: >16.3} {d: >15.3} {d: >14.1}\n", .{
                @tagName(kind), size.rows, size.cols, result.median_ns / 1000, result.min_ns / 1000, bytes,
            });
        }
    }

    try output.print("\nWrapping: {d} iterations/sample, 80 columns, approximately 16 KiB/input\n", .{wrap_iterations});
    try output.writeAll("corpus / mode             input bytes    median us/input    min us/input    MiB/s    lines/input\n");
    const corpora = .{
        .{ "ascii", "The quick brown fox jumps over the lazy dog. " },
        .{ "cjk", "中文测试 日本語の文章 한국어 텍스트 " },
        .{ "emoji_combining", "cafe\u{301} 👩‍💻 🇬🇷 hello 👨‍👩‍👧‍👦 " },
    };
    inline for (corpora) |corpus| {
        const seed = corpus[1];
        const repetitions = (16 * 1024 + seed.len - 1) / seed.len;
        const text = try gpa.alloc(u8, repetitions * seed.len);
        defer gpa.free(text);
        for (0..repetitions) |i| @memcpy(text[i * seed.len ..][0..seed.len], seed);
        for ([_]zooi.wrap.Mode{ .cell, .word }) |mode| {
            const workload: Wrap = .{ .text = text, .mode = mode };
            // Check fragment bounds and completeness outside the timed loop.
            const reference = try workload.collect(true);
            const result = try measure(io, wrap_iterations, sample_count, &workload);
            const calls = wrap_iterations * sample_count;
            if (result.counts.lines != reference.lines * calls or
                result.counts.checksum != reference.checksum *% calls)
                return error.UnstableWrapResult;
            var name_buffer: [64]u8 = undefined;
            const name = try std.fmt.bufPrint(&name_buffer, "{s}/{s}", .{ corpus[0], @tagName(mode) });
            const mib_per_second = @as(f64, @floatFromInt(text.len)) * 1e9 / result.median_ns / (1024 * 1024);
            try output.print("{s: <25} {d: >11} {d: >18.3} {d: >15.3} {d: >8.1} {d: >14}\n", .{
                name, text.len, result.median_ns / 1000, result.min_ns / 1000, mib_per_second, reference.lines,
            });
        }
    }

    try output.print("\nApplication workloads: warmed buffers, output=/dev/null\n", .{});
    try output.writeAll("case                    rows x cols    median us/op    min us/op    bytes/op\n");
    const list_items = try buildListItems(gpa, 1000);
    const wrapped_items = try buildWrappedItems(gpa, 500);
    for ([_]zooi.Size{ .{ .rows = 24, .cols = 80 }, .{ .rows = 60, .cols = 200 } }) |size| {
        for ([_]struct { name: []const u8, kind: TuiListKind }{
            .{ .name = "tui_list_scroll_64", .kind = .scroll_burst },
            .{ .name = "tui_list_resize", .kind = .resize },
        }) |spec| {
            var workload: TuiList = .{
                .screen = zooi.Screen.init(gpa, sink.handle, size),
                .base_size = size,
                .kind = spec.kind,
                .items = list_items,
            };
            defer workload.screen.deinit();
            const result = try measure(io, app_iterations, sample_count, &workload);
            const bytes = @as(f64, @floatFromInt(result.counts.bytes)) /
                @as(f64, @floatFromInt(app_iterations * sample_count));
            try output.print("{s: <23} {d: >3} x {d: <4} {d: >14.3} {d: >12.3} {d: >11.1}\n", .{
                spec.name, size.rows, size.cols, result.median_ns / 1000, result.min_ns / 1000, bytes,
            });
        }

        for ([_]struct { name: []const u8, kind: WrappedListKind, iters: usize }{
            .{ .name = "wrapped_list_scroll", .kind = .scroll, .iters = app_iterations },
            .{ .name = "wrapped_list_resize", .kind = .resize, .iters = relayout_iterations },
        }) |spec| {
            var workload = try WrappedList.init(gpa, sink.handle, size, spec.kind, wrapped_items);
            defer workload.deinit();
            const result = try measure(io, spec.iters, sample_count, &workload);
            const bytes = @as(f64, @floatFromInt(result.counts.bytes)) /
                @as(f64, @floatFromInt(spec.iters * sample_count));
            try output.print("{s: <23} {d: >3} x {d: <4} {d: >14.3} {d: >12.3} {d: >11.1}\n", .{
                spec.name, size.rows, size.cols, result.median_ns / 1000, result.min_ns / 1000, bytes,
            });
        }
    }
    try output.flush();
}
