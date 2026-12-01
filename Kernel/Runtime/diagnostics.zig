const serial = @import("serial.zig");

pub fn beginPanic() void {
    asm volatile ("cli" ::: .{ .memory = true });
    serial.write("\n[Neptune PANIC]: ");
}

pub fn endPanic() noreturn {
    serial.write("\n[Neptune PANIC]: Kernel halted.\n");
    while (true) asm volatile ("hlt");
}

pub fn panic(message: []const u8, _: ?usize) noreturn {
    beginPanic();
    serial.write(message);
    endPanic();
}

pub fn require(result: anyerror!void, subsystem: []const u8) void {
    result catch |err| {
        beginPanic();
        serial.write(subsystem);
        serial.write(" -- ");
        serial.write(@errorName(err));
        endPanic();
    };
}

pub fn writeHex(value: u64) void {
    const digits = "0123456789ABCDEF";
    var buffer: [18]u8 = undefined;

    buffer[0] = '0';
    buffer[1] = 'x';

    for (0..16) |index| {
        const shift: u6 = @intCast((15 - index) * 4);
        const digit = (value >> shift) & 0xf;
        buffer[index + 2] = digits[digit];
    }

    serial.write(&buffer);
}
