pub const BITS_PER_WORD: usize = 64;

pub fn isSet(words: []const u64, bitIndex: usize) bool {
    const wordIndex = bitIndex / BITS_PER_WORD;
    const bitOffset: u6 = @intCast(bitIndex % BITS_PER_WORD);
    const bitMask = @as(u64, 1) << bitOffset;

    return (words[wordIndex] & bitMask) != 0;
}

pub fn set(words: []u64, bitIndex: usize) void {
    const wordIndex = bitIndex / BITS_PER_WORD;
    const bitOffset: u6 = @intCast(bitIndex % BITS_PER_WORD);
    const bitMask = @as(u64, 1) << bitOffset;

    words[wordIndex] |= bitMask;
}

pub fn clear(words: []u64, bitIndex: usize) void {
    const wordIndex = bitIndex / BITS_PER_WORD;
    const bitOffset: u6 = @intCast(bitIndex % BITS_PER_WORD);
    const bitMask = @as(u64, 1) << bitOffset;

    words[wordIndex] &= ~bitMask;
}

pub fn findFirstClear(word: u64) ?usize {
    if (word == ~@as(u64, 0)) {
        return null;
    }

    return @ctz(~word);
}
