const interrupts = @import("interrupts.zig");
const lapic = @import("lapic.zig");
const hpet = @import("../ACPI/hpet.zig");
const pit = @import("pit.zig");

pub const vector: u8 = 0x40;

pub const ReferenceClock = enum {
    hpet,
    pit,
};

const calibrationDurationMs: u32 = 10;
var referenceClock: ReferenceClock = .pit;

var tickCount: u64 = 0;
var tickFrequency: u64 = 0;
var counterFrequency: u64 = 0;

fn onTick() void {
    _ = @atomicRmw(u64, &tickCount, .Add, 1, .monotonic);
}

fn calibrate(clock: ReferenceClock) !u64 {
    lapic.startCalibration();
    defer lapic.stopTimer();

    switch (clock) {
        .hpet => try hpet.waitMs(calibrationDurationMs),
        .pit => try pit.waitMs(calibrationDurationMs),
    }

    const remainingCount = lapic.currentTimerCount();

    if (remainingCount == 0) {
        return error.CalibrationOverflow;
    }

    const elapsedCounts = @as(u64, 0xffff_ffff) - remainingCount;

    if (elapsedCounts == 0) {
        return error.CalibrationFailed;
    }

    return elapsedCounts * 1000 / calibrationDurationMs;
}

pub fn init(requestedFrequency: u32) !void {
    if (tickFrequency != 0) {
        return error.AlreadyInitialized;
    }

    if (requestedFrequency == 0) {
        return error.InvalidFrequency;
    }

    var clock: ReferenceClock = .hpet;
    const countsPerSecond = calibrateHPET() catch blk: {
        clock = .pit;
        break :blk try calibrate(.pit);
    };
    const reloadValue = (countsPerSecond + requestedFrequency / 2) / requestedFrequency;

    if (reloadValue == 0 or reloadValue > 0xffff_ffff) {
        return error.InvalidReloadValue;
    }

    try interrupts.register(vector, onTick);
    @atomicStore(u64, &tickCount, 0, .monotonic);
    counterFrequency = countsPerSecond;
    referenceClock = clock;
    tickFrequency = requestedFrequency;

    lapic.startTimer(vector, @intCast(reloadValue));
}

fn calibrateHPET() !u64 {
    try hpet.init();
    return calibrate(.hpet);
}

pub fn ticks() u64 {
    return @atomicLoad(u64, &tickCount, .monotonic);
}

pub fn frequency() u64 {
    return tickFrequency;
}

pub fn apicFrequency() u64 {
    return counterFrequency;
}

pub fn clockSource() ReferenceClock {
    return referenceClock;
}

pub fn uptimeNs() u64 {
    if (tickFrequency == 0) {
        return 0;
    }

    const elapsedTicks = ticks();
    const seconds = elapsedTicks / tickFrequency;
    const remainingTicks = elapsedTicks % tickFrequency;

    return seconds * 1_000_000_000 + remainingTicks * 1_000_000_000 / tickFrequency;
}

pub fn uptimeMs() u64 {
    return uptimeNs() / 1_000_000;
}

pub fn sleepMs(milliseconds: u32) void {
    if (tickFrequency == 0) {
        @panic("Timer not initialized");
    }

    if (milliseconds == 0) {
        return;
    }

    const flags = asm volatile ("pushfq; popq %[flags]"
        : [flags] "=r" (-> u64),
    );

    if (flags & (1 << 9) == 0) {
        @panic("sleepMs requires enabled interrupts");
    }

    const scaledTicks = @as(u64, milliseconds) * tickFrequency;
    const requiredTicks = scaledTicks / 1000 + @as(u64, @intFromBool(scaledTicks % 1000 != 0)) + 1;
    const startTick = ticks();

    while (ticks() -% startTick < requiredTicks) {
        asm volatile ("hlt");
    }
}

pub fn stop() void {
    lapic.stopTimer();
}
