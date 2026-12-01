export fn memset(destination: [*]u8, value: c_int, length: usize) callconv(.c) [*]u8 {
    const byteValue: u8 = @truncate(@as(c_uint, @bitCast(value)));
    const bytes: [*]volatile u8 = destination;

    for (0..length) |index| {
        bytes[index] = byteValue;
    }

    return destination;
}

export fn memcpy(destination: [*]u8, source: [*]const u8, length: usize) callconv(.c) [*]u8 {
    const destinationBytes: [*]volatile u8 = destination;
    const sourceBytes: [*]const volatile u8 = source;

    for (0..length) |byteIndex| {
        destinationBytes[byteIndex] = sourceBytes[byteIndex];
    }

    return destination;
}
