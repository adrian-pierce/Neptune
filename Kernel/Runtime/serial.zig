const ports = @import("../CPU/ports.zig");

const COM1 = 0x3f8;

const interruptEnable = COM1 + 1;
const fifoControl = COM1 + 2;
const lineControl = COM1 + 3;
const modemControl = COM1 + 4;
const lineStatus = COM1 + 5;
const transmitReady = 1 << 5;

fn putByte(value: u8) void {
    while (ports.readByte(lineStatus) & transmitReady == 0) {
        asm volatile ("pause");
    }

    ports.writeByte(COM1, value);
}

pub fn init() void {
    ports.writeByte(interruptEnable, 0x00);

    ports.writeByte(lineControl, 0x80);
    ports.writeByte(COM1, 0x01);
    ports.writeByte(COM1 + 1, 0x00);

    ports.writeByte(lineControl, 0x03);
    ports.writeByte(fifoControl, 0xc7);
    ports.writeByte(modemControl, 0x0b);
}

pub fn write(bytes: []const u8) void {
    for (bytes) |byte| {
        if (byte == '\n') putByte('\r');
        putByte(byte);
    }
}
