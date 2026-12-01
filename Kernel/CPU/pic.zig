const ports = @import("ports.zig");

pub fn disable() void {
    ports.writeByte(0x21, 0xff);
    ports.writeByte(0xa1, 0xff);
}
