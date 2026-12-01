const ports = @import("ports.zig");

const frequencyHz: u64 = 1_193_182;

pub fn waitMs(milliseconds: u32) !void {
    const counterValue = (@as(u64, milliseconds) * frequencyHz + 999) / 1000;
    if (counterValue == 0 or counterValue > 65535) {
        return error.InvalidPITDuration;
    }

    const reloadValue: u16 = @intCast(counterValue);
    const previousState = ports.readByte(0x61);

    defer ports.writeByte(0x61, previousState);

    // Disable channel 2 gate and speaker.
    ports.writeByte(0x61, previousState & 0xfc);

    // Channel 2, low/high byte, mode 0, binary.
    ports.writeByte(0x43, 0xb0);

    ports.writeByte(0x42, @truncate(reloadValue));
    ports.writeByte(0x42, @truncate(reloadValue >> 8));

    // Verify that the output is initially low.
    if (ports.readByte(0x61) & 0x20 != 0) {
        return error.PITUnavailable;
    }

    // Start the countdown.
    ports.writeByte(0x61, (previousState & 0xfc) | 1);

    var remainingPolls: usize = 50_000_000;
    while (remainingPolls > 0) : (remainingPolls -= 1) {
        if (ports.readByte(0x61) & 0x20 != 0) {
            return;
        }

        asm volatile ("pause");
    }

    return error.PITTimeout;
}
