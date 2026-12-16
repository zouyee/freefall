const std = @import("std");
const protocol = @import("../core/protocol.zig");
const media = @import("../core/media.zig");

const schema_source = @embedFile("../../../protocol/freefall-protocol.v1.json");

fn loadSchema(allocator: std.mem.Allocator) !std.json.Parsed(std.json.Value) {
    return std.json.parseFromSlice(std.json.Value, allocator, schema_source, .{});
}

fn schemaHasEvent(schema: std.json.Value, direction: []const u8, event: []const u8) bool {
    const defs = schema.object.get("$defs").?.object;
    var it = defs.iterator();
    while (it.next()) |entry| {
        const def = entry.value_ptr.*;
        const dir_value = def.object.get("x-direction") orelse continue;
        if (!std.mem.eql(u8, dir_value.string, direction)) continue;
        const events_value = def.object.get("x-events") orelse continue;
        for (events_value.array.items) |item| {
            if (std.mem.eql(u8, item.string, event)) return true;
        }
    }
    return false;
}

fn expectEventSet(schema: std.json.Value, direction: []const u8, expected: []const []const u8) !void {
    for (expected) |event| {
        try std.testing.expect(schemaHasEvent(schema, direction, event));
    }

    var actual_count: usize = 0;
    const defs = schema.object.get("$defs").?.object;
    var it = defs.iterator();
    while (it.next()) |entry| {
        const def = entry.value_ptr.*;
        const dir_value = def.object.get("x-direction") orelse continue;
        if (!std.mem.eql(u8, dir_value.string, direction)) continue;
        const events_value = def.object.get("x-events") orelse continue;
        for (events_value.array.items) |item| {
            actual_count += 1;
            var found = false;
            for (expected) |event| {
                if (std.mem.eql(u8, item.string, event)) found = true;
            }
            try std.testing.expect(found);
        }
    }
    try std.testing.expectEqual(expected.len, actual_count);
}

fn expectKeysFit(schema: std.json.Value, def_name: []const u8, payload: anytype) !void {
    const allocator = std.testing.allocator;
    const text = try protocol.toJson(allocator, payload);
    defer allocator.free(text);
    var parsed = try std.json.parseFromSlice(std.json.Value, allocator, text, .{});
    defer parsed.deinit();

    const definition = schema.object.get("$defs").?.object.get(def_name).?;
    const properties = definition.object.get("properties").?.object;
    var keys = parsed.value.object.iterator();
    while (keys.next()) |entry| {
        try std.testing.expect(properties.contains(entry.key_ptr.*));
    }
    if (definition.object.get("required")) |required| {
        for (required.array.items) |key| {
            try std.testing.expect(parsed.value.object.contains(key.string));
        }
    }
}

fn expectBrainParseError(text: []const u8) !void {
    var parsed = protocol.parseBrainEvent(std.testing.allocator, text) catch return;
    parsed.deinit();
    return error.ExpectedBrainParseFailure;
}

test "events media header modes capabilities and endpoint match the schema" {
    var parsed = try loadSchema(std.testing.allocator);
    defer parsed.deinit();
    const schema = parsed.value;

    try expectEventSet(schema, "client-to-brain", &protocol.CLIENT_TO_BRAIN);
    try expectEventSet(schema, "brain-to-client", &protocol.BRAIN_TO_CLIENT);
    try std.testing.expectEqual(
        @as(i64, media.HEADER_BYTES),
        schema.object.get("x-media").?.object.get("header_bytes").?.integer,
    );
    try std.testing.expectEqualStrings(
        protocol.Mode.default().asStr(),
        schema.object.get("x-default-mode").?.string,
    );

    const modes = [_]protocol.Mode{ .dry_run, .background, .drive, .guide };
    const schema_modes = schema.object.get("x-modes").?.array.items;
    try std.testing.expectEqual(modes.len, schema_modes.len);
    for (modes, schema_modes) |mode, item| {
        try std.testing.expectEqualStrings(mode.asStr(), item.string);
    }

    const endpoint = schema.object.get("x-endpoint").?.object;
    try std.testing.expectEqualStrings(protocol.DEFAULT_BRAIN_URL, endpoint.get("default_url").?.string);
    try std.testing.expectEqualStrings(protocol.SESSION_PATH, endpoint.get("path").?.string);

    const capabilities = schema.object.get("x-capabilities").?.array.items;
    for (protocol.CAPABILITIES) |capability| {
        var found = false;
        for (capabilities) |item| {
            if (std.mem.eql(u8, capability, item.string)) found = true;
        }
        try std.testing.expect(found);
    }

    const platforms = schema.object.get("$defs").?.object.get("SessionCreate").?
        .object.get("properties").?.object.get("platform").?.object.get("enum").?.array.items;
    try std.testing.expectEqual(protocol.PLATFORMS.len, platforms.len);
    for (protocol.PLATFORMS, platforms) |platform, item| {
        try std.testing.expectEqualStrings(platform, item.string);
    }
}

test "client payload JSON contains only schema properties and every required key" {
    var parsed = try loadSchema(std.testing.allocator);
    defer parsed.deinit();
    const schema = parsed.value;

    const display = protocol.Display{
        .id = 1,
        .width_pt = 1280,
        .height_pt = 800,
        .scale = 1,
        .origin = .{ 0, 0 },
    };
    try expectKeysFit(schema, "Display", display);

    const displays = [_]protocol.Display{display};
    const modes = [_]protocol.Mode{ .dry_run, .background };
    const capabilities = [_][]const u8{ "ax.query", "ax.elements" };
    const session_create = protocol.SessionCreate{
        .client = "freefall-windows/0.1",
        .displays = &displays,
        .modes = &modes,
        .mode = .background,
        .input_backend = "uia",
        .target_app = "FixtureApp",
        .capabilities = &capabilities,
        .platform = "windows",
    };
    try expectKeysFit(schema, "SessionCreate", session_create);

    const changed_rect = [_]i64{};
    const frame_meta = protocol.FrameMeta{
        .seq = 1,
        .width = 2,
        .height = 3,
        .display = 1,
        .scale = 1,
        .changed_rect = &changed_rect,
        .region = .{ 0, 0, 0, 0 },
        .windows = 1,
    };
    try expectKeysFit(schema, "FrameMeta", frame_meta);

    const result = protocol.CommandResult{
        .cmd_id = "c",
        .ok = false,
        .at = 1,
        .error = "stale_target",
        .observed = .{ .object = .empty },
    };
    try expectKeysFit(schema, "CommandResult", result);
    const results = [_]protocol.CommandResult{result};
    try expectKeysFit(schema, "CommandResults", protocol.CommandResults{ .results = &results });

    const nack = protocol.InputNack{
        .scope = .user_input,
        .cmd_ids = &.{},
        .released = &.{},
    };
    try expectKeysFit(schema, "InputNack", nack);
    const nack_json = try protocol.toJson(std.testing.allocator, nack);
    defer std.testing.allocator.free(nack_json);
    try std.testing.expect(std.mem.indexOf(u8, nack_json, "\"scope\":\"user-input\"") != null);

    try expectKeysFit(schema, "ConfirmReply", protocol.ConfirmReply{
        .confirm_id = "c",
        .approved = false,
    });
    try expectKeysFit(schema, "ClientState", protocol.ClientState{
        .held = &.{},
        .frontmost_app = null,
        .pointer = .{ .x = 1, .y = 2 },
        .drive_consent = false,
    });

    const element = protocol.AxElement{
        .n = 1,
        .role = "button",
        .title = "Go",
        .enabled = false,
        .x = 1,
        .y = 1,
        .w = 4,
        .h = 4,
    };
    try expectKeysFit(schema, "AXElement", element);
    const elements = [_]protocol.AxElement{element};
    try expectKeysFit(schema, "AXElements", protocol.AxElements{
        .table = "t1",
        .frame_seq = 1,
        .frame = .{ 10, 10 },
        .elements = &elements,
        .truncated = true,
    });
    try expectKeysFit(schema, "AXResult", protocol.AxResult{
        .query_id = "q",
        .app = null,
        .elements = &elements,
        .frame = .{ 10, 10 },
    });
    try expectKeysFit(schema, "TaskAction", protocol.TaskAction{
        .task_id = .{ .integer = 1 },
    });
    try expectKeysFit(schema, "TaskAction", protocol.TaskAction{
        .task_id = .{ .string = "task-1" },
    });
}

test "optional payload fields follow Rust null and omission behavior" {
    const allocator = std.testing.allocator;
    const state_json = try protocol.toJson(allocator, protocol.ClientState{
        .held = &.{},
        .frontmost_app = null,
        .pointer = .{ .x = 1, .y = 2 },
    });
    defer allocator.free(state_json);
    var state = try std.json.parseFromSlice(std.json.Value, allocator, state_json, .{});
    defer state.deinit();
    try std.testing.expect(state.value.object.contains("frontmost_app"));
    try std.testing.expectEqual(std.json.Value.null, state.value.object.get("frontmost_app").?);
    try std.testing.expect(!state.value.object.contains("drive_consent"));

    const result_json = try protocol.toJson(allocator, protocol.AxResult{
        .query_id = "q",
        .app = null,
        .elements = &.{},
    });
    defer allocator.free(result_json);
    var result = try std.json.parseFromSlice(std.json.Value, allocator, result_json, .{});
    defer result.deinit();
    try std.testing.expect(result.value.object.contains("app"));
    try std.testing.expectEqual(std.json.Value.null, result.value.object.get("app").?);
    try std.testing.expect(!result.value.object.contains("frame"));

    const session_json = try protocol.toJson(allocator, protocol.SessionCreate{
        .client = "freefall-test/0.1",
        .displays = &.{},
        .modes = &.{.dry_run},
        .mode = .dry_run,
        .input_backend = "test",
        .capabilities = &.{},
    });
    defer allocator.free(session_json);
    var session = try std.json.parseFromSlice(std.json.Value, allocator, session_json, .{});
    defer session.deinit();
    try std.testing.expect(!session.value.object.contains("target_app"));
    try std.testing.expect(!session.value.object.contains("drive_consent"));
    try std.testing.expect(!session.value.object.contains("platform"));
}

test "modes use wire names and preserve non-posting behavior" {
    try std.testing.expectEqual(protocol.Mode.dry_run, protocol.Mode.default());
    try std.testing.expectEqualStrings("dry-run", protocol.Mode.dry_run.asStr());
    try std.testing.expectEqualStrings("background", protocol.Mode.background.asStr());
    try std.testing.expectEqualStrings("drive", protocol.Mode.drive.asStr());
    try std.testing.expectEqualStrings("guide", protocol.Mode.guide.asStr());
    try std.testing.expectEqual(protocol.Mode.drive, protocol.Mode.parse("drive").?);
    try std.testing.expectEqual(protocol.Mode.guide, protocol.Mode.parse("guide").?);
    try std.testing.expect(protocol.Mode.parse("invalid") == null);
    try std.testing.expect(protocol.Mode.dry_run.postsNothing());
    try std.testing.expect(protocol.Mode.guide.postsNothing());
    try std.testing.expect(!protocol.Mode.background.postsNothing());
    try std.testing.expect(!protocol.Mode.drive.postsNothing());

    const json = try protocol.toJson(std.testing.allocator, protocol.Mode.dry_run);
    defer std.testing.allocator.free(json);
    try std.testing.expectEqualStrings("\"dry-run\"", json);
}

test "platform comes from the client binary" {
    try std.testing.expectEqualStrings("windows", protocol.platformOf("freefall-windows/0.1").?);
    try std.testing.expectEqualStrings("linux", protocol.platformOf("freefall-linux/0.1").?);
    try std.testing.expect(protocol.platformOf("freefall-test/0.1") == null);
    try std.testing.expect(protocol.platformOf("freefall-windows-evil/0.1") == null);
}

test "client envelope encoding uses stable event ids and optional session" {
    const allocator = std.testing.allocator;
    const text = try protocol.encode(
        allocator,
        protocol.ev.TASK_FINISH,
        "s",
        1,
        42,
        protocol.TaskAction{ .task_id = .{ .integer = 1 } },
    );
    defer allocator.free(text);
    var parsed = try std.json.parseFromSlice(std.json.Value, allocator, text, .{});
    defer parsed.deinit();
    try std.testing.expectEqualStrings("task.finish", parsed.value.object.get("type").?.string);
    try std.testing.expectEqualStrings("evt_000000000000002a", parsed.value.object.get("id").?.string);
    try std.testing.expectEqualStrings("s", parsed.value.object.get("session").?.string);
    try std.testing.expectEqual(@as(i64, 1), parsed.value.object.get("data").?.object.get("task_id").?.integer);

    const without_session = try protocol.encode(
        allocator,
        protocol.ev.TASK_DISMISS,
        null,
        0,
        1,
        protocol.TaskAction{ .task_id = .{ .string = "t" } },
    );
    defer allocator.free(without_session);
    var parsed_without = try std.json.parseFromSlice(std.json.Value, allocator, without_session, .{});
    defer parsed_without.deinit();
    try std.testing.expect(!parsed_without.value.object.contains("session"));
}

test "every brain-to-client payload example in the schema decodes" {
    const allocator = std.testing.allocator;
    var parsed_schema = try loadSchema(allocator);
    defer parsed_schema.deinit();

    var decoded_count: usize = 0;
    const defs = parsed_schema.value.object.get("$defs").?.object;
    var it = defs.iterator();
    while (it.next()) |entry| {
        const def = entry.value_ptr.*;
        const direction = def.object.get("x-direction") orelse continue;
        if (!std.mem.eql(u8, direction.string, "brain-to-client")) continue;
        const events_value = def.object.get("x-events") orelse continue;
        const examples_value = def.object.get("examples") orelse continue;
        for (events_value.array.items) |kind| {
            for (examples_value.array.items) |example| {
                var out: std.Io.Writer.Allocating = .init(allocator);
                defer out.deinit();
                var writer: std.json.Stringify = .{ .writer = &out.writer };
                try writer.beginObject();
                try writer.objectField("type");
                try writer.write(kind.string);
                try writer.objectField("id");
                try writer.write("e");
                try writer.objectField("session");
                try writer.write("s");
                try writer.objectField("ts");
                try writer.write(1.0);
                try writer.objectField("data");
                try writer.write(example);
                try writer.endObject();

                var event = protocol.parseBrainEvent(allocator, out.written()) catch |err| {
                    std.debug.print("failed brain example {s} {s}: {s}\n", .{
                        entry.key_ptr.*,
                        kind.string,
                        @errorName(err),
                    });
                    return err;
                };
                event.deinit();
                decoded_count += 1;
            }
        }
    }
    try std.testing.expect(decoded_count >= 15);
}

test "known brain events decode into typed payloads" {
    const allocator = std.testing.allocator;
    const commands_text =
        \\{"type":"computer.commands","id":"e","session":"s","ts":1,
        \\"data":{"cmds":[{"cmd_id":"c1","line":"click 10 20","seq":3,"frame_seq":3,
        \\"mode":"dry-run","target":{"x":10,"y":20,"display":1}}]}}
    ;
    var commands = try protocol.parseBrainEvent(allocator, commands_text);
    defer commands.deinit();
    switch (commands.value) {
        .commands => |payload| {
            try std.testing.expectEqual(@as(usize, 1), payload.cmds.len);
            try std.testing.expectEqual(protocol.Mode.dry_run, payload.cmds[0].mode.?);
            try std.testing.expectEqual(@as(u32, 1), payload.cmds[0].target.?.display.?);
        },
        else => return error.ExpectedCommandsEvent,
    }

    var other = try protocol.parseBrainEvent(
        allocator,
        "{\"type\":\"clock.report\",\"data\":{\"cmd_id\":\"c\"}}",
    );
    defer other.deinit();
    switch (other.value) {
        .other => |kind| try std.testing.expectEqualStrings("clock.report", kind),
        else => return error.ExpectedOtherEvent,
    }

    var say = try protocol.parseBrainEvent(allocator, "{\"type\":\"say\",\"data\":{\"text\":\"hello\"}}");
    defer say.deinit();
    switch (say.value) {
        .say => |payload| try std.testing.expectEqualStrings("hello", payload.text),
        else => return error.ExpectedSayEvent,
    }
}

test "malformed envelopes and known payload data are rejected" {
    try expectBrainParseError("not json");
    try expectBrainParseError("{\"data\":{}}");
    try expectBrainParseError("{\"type\":\"say\"}");
    try expectBrainParseError("{\"type\":1,\"data\":{}}");
    try expectBrainParseError("{\"type\":\"nope\",\"data\":{}}");
    try expectBrainParseError("{\"type\":\"say\",\"data\":{}}");
    try expectBrainParseError("{\"type\":\"computer.commands\",\"data\":{\"cmds\":[{\"cmd_id\":\"c\",\"line\":\"click 1 2\",\"mode\":\"bad\"}]}}");
}

test "media header matches Python big-endian struct layout and round trips" {
    const allocator = std.testing.allocator;
    const frame = try media.encode(allocator, .screen_frame, 0.5, 17, "jpeg");
    defer allocator.free(frame);
    try std.testing.expectEqualSlices(u8, &.{
        1, 0x3f, 0xe0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 17,
    }, frame[0..media.HEADER_BYTES]);

    const decoded = try media.decode(frame);
    try std.testing.expectEqual(media.MediaKind.screen_frame, decoded.kind);
    try std.testing.expectEqual(@as(f64, 0.5), decoded.ts);
    try std.testing.expectEqual(@as(u32, 17), decoded.seq);
    try std.testing.expectEqualSlices(u8, "jpeg", decoded.payload);

    const voice = try media.encode(allocator, .voice_out, 2.5, 9, "pcm");
    defer allocator.free(voice);
    const decoded_voice = try media.decode(voice);
    try std.testing.expectEqual(media.MediaKind.voice_out, decoded_voice.kind);
    try std.testing.expectEqual(media.MediaKind.audio_in, media.MediaKind.fromByte(2).?);
    try std.testing.expect(media.MediaKind.fromByte(0) == null);
}

test "media decoder rejects short unknown and invalid timestamp frames" {
    const allocator = std.testing.allocator;
    const frame = try media.encode(allocator, .screen_frame, 0.5, 17, "jpeg");
    defer allocator.free(frame);
    try std.testing.expectError(error.ShortMediaFrame, media.decode(frame[0..5]));

    var unknown = try allocator.dupe(u8, frame);
    defer allocator.free(unknown);
    unknown[0] = 99;
    try std.testing.expectError(error.UnknownMediaKind, media.decode(unknown));

    const nan_frame = try media.encode(allocator, .voice_out, std.math.nan(f64), 1, "");
    defer allocator.free(nan_frame);
    try std.testing.expectError(error.InvalidMediaTimestamp, media.decode(nan_frame));

    const infinite_frame = try media.encode(allocator, .voice_out, std.math.inf(f64), 1, "");
    defer allocator.free(infinite_frame);
    try std.testing.expectError(error.InvalidMediaTimestamp, media.decode(infinite_frame));

    const negative_frame = try media.encode(allocator, .voice_out, -0.1, 1, "");
    defer allocator.free(negative_frame);
    try std.testing.expectError(error.InvalidMediaTimestamp, media.decode(negative_frame));
}
