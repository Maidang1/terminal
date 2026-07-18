const SemanticCommands = @This();

const std = @import("std");
const Allocator = std.mem.Allocator;
const Screen = @import("Screen.zig");
const ScreenSet = @import("ScreenSet.zig");
const ScreenFormatter = @import("formatter.zig").ScreenFormatter;
const Selection = @import("Selection.zig");
const Pin = @import("PageList.zig").Pin;

pub const capacity: usize = 100;

enabled: bool = false,
next_id: u64 = 1,
entries: std.ArrayListUnmanaged(Entry) = .empty,

pub const State = enum(u8) {
    running,
    completed,
};

pub const Info = struct {
    id: u64,
    state: State,
    revision: u64,
    available: bool,
};

pub const Output = union(enum) {
    not_found,
    expired,
    value: Value,

    pub const Value = struct {
        state: State,
        revision: u64,
        text: [:0]const u8,
        truncated_before: bool,
    };
};

const Entry = struct {
    id: u64,
    state: State,
    revision: u64 = 0,
    screen_key: ScreenSet.Key,
    prompt: *Pin,
    completed_hash: ?u64 = null,

    fn deinit(self: Entry, screens: *ScreenSet) void {
        const screen = screens.get(self.screen_key) orelse return;
        screen.pages.untrackPin(self.prompt);
    }

    fn expired(self: Entry) bool {
        return self.prompt.garbage;
    }
};

pub fn deinit(self: *SemanticCommands, alloc: Allocator, screens: *ScreenSet) void {
    self.clear(screens);
    self.entries.deinit(alloc);
    self.* = undefined;
}

pub fn setEnabled(
    self: *SemanticCommands,
    enabled: bool,
    screens: *ScreenSet,
) void {
    if (self.enabled == enabled) return;
    self.enabled = enabled;
    if (!enabled) self.clear(screens);
}

pub fn clear(self: *SemanticCommands, screens: *ScreenSet) void {
    for (self.entries.items) |entry| entry.deinit(screens);
    self.entries.clearRetainingCapacity();
}

/// Begin tracking the OSC 133 command at the active cursor. This retains only
/// semantic boundary pins; command output remains owned by live scrollback.
pub fn start(
    self: *SemanticCommands,
    alloc: Allocator,
    screens: *ScreenSet,
) Allocator.Error!?Info {
    if (!self.enabled) return null;

    var scan_index = self.entries.items.len;
    while (scan_index > 0) {
        scan_index -= 1;
        const entry = &self.entries.items[scan_index];
        if (entry.expired()) {
            const removed = self.entries.orderedRemove(scan_index);
            removed.deinit(screens);
            continue;
        }
        if (entry.state == .running and entry.screen_key == screens.active_key) {
            return .{
                .id = entry.id,
                .state = entry.state,
                .revision = entry.revision,
                .available = true,
            };
        }
    }

    var prompt_it = screens.active.cursor.page_pin.*.promptIterator(.left_up, null);
    const prompt = prompt_it.next() orelse return null;

    while (self.entries.items.len >= capacity) {
        const index = for (self.entries.items, 0..) |entry, i| {
            if (entry.state == .completed) break i;
        } else return null;
        const removed = self.entries.orderedRemove(index);
        removed.deinit(screens);
    }

    const tracked_prompt = try screens.active.pages.trackPin(prompt);
    errdefer screens.active.pages.untrackPin(tracked_prompt);

    const id = self.nextID();
    try self.entries.append(alloc, .{
        .id = id,
        .state = .running,
        .screen_key = screens.active_key,
        .prompt = tracked_prompt,
    });

    return .{
        .id = id,
        .state = .running,
        .revision = 0,
        .available = true,
    };
}

/// Complete the most recent running command. Boundary discovery and integrity
/// hashing are deferred to an authorized read so this remains O(1) on the
/// terminal ingestion path.
pub fn finish(
    self: *SemanticCommands,
    screens: *ScreenSet,
) Allocator.Error!?Info {
    if (!self.enabled) return null;

    var i = self.entries.items.len;
    while (i > 0) {
        i -= 1;
        const entry = &self.entries.items[i];
        if (entry.state != .running or entry.screen_key != screens.active_key) continue;

        if (screens.get(entry.screen_key) == null) return null;
        entry.state = .completed;

        return self.info(entry.id);
    }

    return null;
}

/// Mark the running command as potentially changed. This is deliberately a
/// counter only; no content is copied on the terminal ingestion path.
pub fn changed(self: *SemanticCommands, screens: *const ScreenSet) void {
    if (!self.enabled) return;
    var i = self.entries.items.len;
    while (i > 0) {
        i -= 1;
        const entry = &self.entries.items[i];
        if (entry.state != .running or entry.screen_key != screens.active_key) continue;
        entry.revision +|= 1;
        return;
    }
}

pub fn info(self: *const SemanticCommands, id: u64) ?Info {
    const entry = self.find(id) orelse return null;
    return .{
        .id = entry.id,
        .state = entry.state,
        .revision = entry.revision,
        .available = !entry.expired(),
    };
}

/// Format a bounded logical-text tail for a tracked command. The formatter
/// writes into a ring buffer, so allocation never scales with scrollback size.
pub fn output(
    self: *SemanticCommands,
    alloc: Allocator,
    screens: *ScreenSet,
    id: u64,
    max_bytes: usize,
) Allocator.Error!Output {
    std.debug.assert(max_bytes > 0);

    const entry = self.findMut(id) orelse return .not_found;
    if (entry.expired()) return .expired;
    const screen = screens.get(entry.screen_key) orelse return .expired;

    const selection: ?Selection = if (screen.pages.highlightSemanticContent(
        entry.prompt.*,
        .output,
    )) |bounds|
        .init(bounds.start, bounds.end, false)
    else
        null;

    var tail = try TailWriter.init(alloc, max_bytes);
    defer tail.deinit(alloc);

    if (selection) |value| {
        var formatter: ScreenFormatter = .init(screen, .{
            .emit = .plain,
            .unwrap = true,
            .trim = true,
        });
        formatter.content = .{ .selection = value };
        formatter.format(&tail.writer) catch return error.OutOfMemory;
    }

    if (entry.state == .completed) {
        const current_hash = tail.hasher.final();
        if (entry.completed_hash) |expected| {
            if (expected != current_hash) return .expired;
        } else {
            entry.completed_hash = current_hash;
        }
    }

    const text = try tail.toOwnedSliceSentinel(alloc);
    return .{ .value = .{
        .state = entry.state,
        .revision = entry.revision,
        .text = text,
        .truncated_before = tail.total_bytes > text.len,
    } };
}

fn find(self: *const SemanticCommands, id: u64) ?*const Entry {
    for (self.entries.items) |*entry| {
        if (entry.id == id) return entry;
    }
    return null;
}

fn findMut(self: *SemanticCommands, id: u64) ?*Entry {
    for (self.entries.items) |*entry| {
        if (entry.id == id) return entry;
    }
    return null;
}

fn nextID(self: *SemanticCommands) u64 {
    const result = self.next_id;
    self.next_id +%= 1;
    if (self.next_id == 0) self.next_id = 1;
    return result;
}

const TailWriter = struct {
    writer: std.Io.Writer,
    storage: []u8,
    hasher: std.hash.Wyhash = std.hash.Wyhash.init(0),
    start: usize = 0,
    len: usize = 0,
    total_bytes: u64 = 0,

    fn init(alloc: Allocator, capacity_bytes: usize) Allocator.Error!TailWriter {
        return .{
            .writer = .{
                .vtable = &.{ .drain = drain },
                .buffer = &.{},
            },
            .storage = try alloc.alloc(u8, capacity_bytes),
        };
    }

    fn deinit(self: *TailWriter, alloc: Allocator) void {
        alloc.free(self.storage);
        self.* = undefined;
    }

    fn drain(
        writer: *std.Io.Writer,
        data: []const []const u8,
        splat: usize,
    ) std.Io.Writer.Error!usize {
        const self: *TailWriter = @alignCast(@fieldParentPtr("writer", writer));
        std.debug.assert(writer.end == 0);
        std.debug.assert(data.len > 0);

        const slices = data[0 .. data.len - 1];
        const pattern = data[data.len - 1];
        var written: usize = 0;
        for (slices) |bytes| {
            self.append(bytes);
            written += bytes.len;
        }
        for (0..splat) |_| {
            self.append(pattern);
            written += pattern.len;
        }
        return written;
    }

    fn append(self: *TailWriter, bytes: []const u8) void {
        self.total_bytes +|= bytes.len;
        self.hasher.update(bytes);
        if (bytes.len >= self.storage.len) {
            @memcpy(self.storage, bytes[bytes.len - self.storage.len ..]);
            self.start = 0;
            self.len = self.storage.len;
            return;
        }

        for (bytes) |byte| {
            if (self.len < self.storage.len) {
                const index = (self.start + self.len) % self.storage.len;
                self.storage[index] = byte;
                self.len += 1;
            } else {
                self.storage[self.start] = byte;
                self.start = (self.start + 1) % self.storage.len;
            }
        }
    }

    fn toOwnedSliceSentinel(
        self: *const TailWriter,
        alloc: Allocator,
    ) Allocator.Error![:0]const u8 {
        var leading_continuations: usize = 0;
        while (leading_continuations < self.len) : (leading_continuations += 1) {
            const byte = self.storage[(self.start + leading_continuations) % self.storage.len];
            if (byte & 0xC0 != 0x80) break;
        }

        const result_len = self.len - leading_continuations;
        const result = try alloc.allocSentinel(u8, result_len, 0);
        for (0..result_len) |index| {
            result[index] = self.storage[
                (self.start + leading_continuations + index) % self.storage.len
            ];
        }
        return result;
    }
};

test "SemanticCommands TailWriter bounds fragmented UTF-8 output" {
    const testing = std.testing;
    const alloc = testing.allocator;

    var tail = try TailWriter.init(alloc, 6);
    defer tail.deinit(alloc);
    try tail.writer.writeAll("prefix-");
    try tail.writer.writeAll("\xE4\xB8\xAD");
    try tail.writer.writeAll("-end");

    const result = try tail.toOwnedSliceSentinel(alloc);
    defer alloc.free(result);
    try testing.expectEqualStrings("-end", result);
    try testing.expectEqual(@as(u64, 14), tail.total_bytes);
}

test "SemanticCommands tracks live output and expires mutated completion" {
    const testing = std.testing;
    const alloc = testing.allocator;

    var screens: ScreenSet = try .init(alloc, .default);
    defer screens.deinit(alloc);
    var commands: SemanticCommands = .{};
    defer commands.deinit(alloc, &screens);

    const initial_pin_count = screens.active.pages.countTrackedPins();
    try testing.expect(try commands.start(alloc, &screens) == null);
    try testing.expectEqual(initial_pin_count, screens.active.pages.countTrackedPins());

    commands.setEnabled(true, &screens);
    screens.active.cursorSetSemanticContent(.{ .prompt = .initial });
    const started = (try commands.start(alloc, &screens)).?;
    try testing.expectEqual(State.running, started.state);
    try testing.expectEqual(initial_pin_count + 1, screens.active.pages.countTrackedPins());

    const duplicate = (try commands.start(alloc, &screens)).?;
    try testing.expectEqual(started.id, duplicate.id);
    try testing.expectEqual(@as(usize, 1), commands.entries.items.len);
    try testing.expectEqual(initial_pin_count + 1, screens.active.pages.countTrackedPins());

    const output_cell = screens.active.cursor.page_pin.node.data.getRowAndCell(1, 0).cell;
    output_cell.* = .{
        .content_tag = .codepoint,
        .content = .{ .codepoint = 'x' },
        .semantic_content = .output,
    };
    commands.changed(&screens);

    const running = try commands.output(alloc, &screens, started.id, 16);
    switch (running) {
        .value => |value| {
            defer alloc.free(value.text);
            try testing.expectEqual(State.running, value.state);
            try testing.expectEqual(@as(u64, 1), value.revision);
            try testing.expectEqualStrings("x", value.text);
        },
        else => return error.TestUnexpectedResult,
    }

    const finished = (try commands.finish(&screens)).?;
    try testing.expectEqual(State.completed, finished.state);
    const completed = try commands.output(alloc, &screens, started.id, 16);
    switch (completed) {
        .value => |value| {
            defer alloc.free(value.text);
            try testing.expectEqual(State.completed, value.state);
            try testing.expectEqualStrings("x", value.text);
        },
        else => return error.TestUnexpectedResult,
    }

    output_cell.content.codepoint = 'y';
    try testing.expect(try commands.output(alloc, &screens, started.id, 16) == .expired);

    commands.setEnabled(false, &screens);
    try testing.expect(commands.info(started.id) == null);
    try testing.expectEqual(initial_pin_count, screens.active.pages.countTrackedPins());
}

test "SemanticCommands finishes only the active screen command" {
    const testing = std.testing;
    const alloc = testing.allocator;

    var screens: ScreenSet = try .init(alloc, .default);
    defer screens.deinit(alloc);
    _ = try screens.getInit(alloc, .alternate, .default);

    var commands: SemanticCommands = .{};
    defer commands.deinit(alloc, &screens);
    commands.setEnabled(true, &screens);

    screens.active.cursorSetSemanticContent(.{ .prompt = .initial });
    const primary = (try commands.start(alloc, &screens)).?;

    screens.switchTo(.alternate);
    screens.active.cursorSetSemanticContent(.{ .prompt = .initial });
    const alternate = (try commands.start(alloc, &screens)).?;

    screens.switchTo(.primary);
    commands.changed(&screens);
    try testing.expectEqual(@as(u64, 1), commands.info(primary.id).?.revision);
    try testing.expectEqual(@as(u64, 0), commands.info(alternate.id).?.revision);

    const primary_finished = (try commands.finish(&screens)).?;
    try testing.expectEqual(primary.id, primary_finished.id);
    try testing.expectEqual(State.completed, commands.info(primary.id).?.state);
    try testing.expectEqual(State.running, commands.info(alternate.id).?.state);

    screens.switchTo(.alternate);
    const alternate_finished = (try commands.finish(&screens)).?;
    try testing.expectEqual(alternate.id, alternate_finished.id);
    try testing.expectEqual(State.completed, commands.info(alternate.id).?.state);
}

test "SemanticCommands changed hot path stays below input budget" {
    const testing = std.testing;
    const alloc = testing.allocator;
    const sample_count = 100;
    const iterations_per_sample = 10_000;

    var screens: ScreenSet = try .init(alloc, .default);
    defer screens.deinit(alloc);

    var disabled: SemanticCommands = .{};
    defer disabled.deinit(alloc, &screens);

    var enabled: SemanticCommands = .{};
    defer enabled.deinit(alloc, &screens);
    enabled.setEnabled(true, &screens);
    screens.active.cursorSetSemanticContent(.{ .prompt = .initial });
    _ = (try enabled.start(alloc, &screens)).?;

    for (0..iterations_per_sample) |_| {
        disabled.changed(&screens);
        enabled.changed(&screens);
    }

    var disabled_ns: [sample_count]u64 = undefined;
    var enabled_ns: [sample_count]u64 = undefined;
    for (0..sample_count) |sample| {
        const disabled_start = try std.time.Instant.now();
        for (0..iterations_per_sample) |_| {
            disabled.changed(&screens);
            std.mem.doNotOptimizeAway(disabled.enabled);
        }
        disabled_ns[sample] = (try std.time.Instant.now()).since(disabled_start) /
            iterations_per_sample;

        const enabled_start = try std.time.Instant.now();
        for (0..iterations_per_sample) |_| {
            enabled.changed(&screens);
            std.mem.doNotOptimizeAway(enabled.entries.items[0].revision);
        }
        enabled_ns[sample] = (try std.time.Instant.now()).since(enabled_start) /
            iterations_per_sample;
    }

    std.mem.sort(u64, disabled_ns[0..], {}, std.sort.asc(u64));
    std.mem.sort(u64, enabled_ns[0..], {}, std.sort.asc(u64));
    const p95_index = (sample_count * 95 + 99) / 100 - 1;
    const disabled_p95 = disabled_ns[p95_index];
    const enabled_p95 = enabled_ns[p95_index];
    const added_p95 = enabled_p95 -| disabled_p95;

    std.debug.print(
        "SemanticCommands.changed p95: disabled={d}ns enabled={d}ns added={d}ns\n",
        .{ disabled_p95, enabled_p95, added_p95 },
    );
    try testing.expect(added_p95 <= std.time.ns_per_ms);
}
