const std = @import("std");
const builtin = @import("builtin");
const zmq = @import("libzmq");
const log = @import("std").log.warn;

const errno = @import("errno.zig").errno;
const strerror = @import("errno.zig").strerror;

const Socket = @import("socket.zig").Socket;
const Events = @import("events.zig").Events;

pub const Item = extern struct {
    socket: ?*Socket = null,
    fd: zmq.zmq_fd_t = 0,
    events: Events = .{},
    revents: Events = .{},
};

pub const PollError = error{ SocketInvalid, Interrupted, Unexpected };
pub fn poll(items: []Item, timeout: c_long) PollError!usize {
    return switch (zmq.zmq_poll(
        @ptrCast(items.ptr),
        @intCast(items.len),
        timeout,
    )) {
        -1 => switch (errno()) {
            // zmq.EFAULT is skip since items cannot be null
            zmq.ETERM => PollError.SocketInvalid,
            zmq.EINTR => PollError.Interrupted,
            else => |err| {
                log("{s}\n", .{strerror(err)});
                return PollError.Unexpected;
            },
        },
        else => |size| @intCast(size),
    };
}

const is_windows = builtin.os.tag == .windows;
pub const sigset_align = if (is_windows) 1 else @alignOf(zmq.sigset_t);
pub const Sigset = if (is_windows) anyopaque else std.posix.system.sigset_t;
pub const PpollError = PollError || error{NotSupported};
pub fn ppoll(
    items: []Item,
    timeout: c_long,
    sigmask: ?*align(sigset_align) const Sigset,
) PpollError!usize {
    return switch (zmq.zmq_ppoll(
        @ptrCast(items.ptr),
        @intCast(items.len),
        timeout,
        @ptrCast(sigmask),
    )) {
        -1 => switch (errno()) {
            // zmq.EFAULT is skip since items cannot be null
            zmq.ETERM => PpollError.SocketInvalid,
            zmq.EINTR => PpollError.Interrupted,
            zmq.ENOTSUP => PpollError.NotSupported,
            else => |err| {
                log("{s}\n", .{strerror(err)});
                return PpollError.Unexpected;
            },
        },
        else => |size| @intCast(size),
    };
}

comptime {
    if (!is_windows) {
        std.debug.assert(@sizeOf(Sigset) == @sizeOf(zmq.sigset_t));
    }
}

test poll {
    if (is_windows) {
        const Context = @import("context.zig").Context;
        const Message = @import("Message.zig");

        const t = std.testing;

        var context: *Context = try .init();
        defer context.deinit();

        const pull: *Socket = try .init(context, .pull);
        defer pull.deinit();

        const push: *Socket = try .init(context, .push);
        defer push.deinit();

        try pull.bind("inproc://poll-test");
        try push.connect("inproc://poll-test");

        var items = [_]Item{
            .{ .socket = pull, .events = .in },
        };

        try t.expectEqual(@as(usize, 0), try poll(&items, 0));
        try t.expect(!items[0].revents.pollin);

        try push.sendSlice("hello", .{});

        try t.expectEqual(@as(usize, 1), try poll(&items, 1000));
        try t.expect(items[0].revents.pollin);

        var msg: Message = .empty();
        defer msg.deinit();

        _ = try pull.recvMsg(&msg, .{});
        try t.expectEqualStrings("hello", msg.slice());
    } else {
        var items: [1]Item = .{.{}};
        _ = poll(&items, 0) catch {};

        const sigmask: std.posix.sigset_t align(sigset_align) = std.posix.sigemptyset();
        _ = ppoll(&items, 0, &sigmask) catch {};
    }
}
