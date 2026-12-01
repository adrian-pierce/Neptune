const std = @import("std");
const acpi = @import("acpi.zig");
const mmio = @import("../Memory/mmio.zig");

const capabilitiesRegister = 0x000;
const configurationRegister = 0x010;
const counterRegister = 0x0f0;

const enableCounter: u32 = 1 << 0;
const legacyReplacement: u32 = 1 << 1;

var registers: mmio.Region = undefined;
var periodFs: u64 = 0;
var counterIs64Bit: bool = false;
var initialized: bool = false;

pub fn init() !void {
    if (initialized) {
        return error.AlreadyInitialized;
    }

    const table = try acpi.findTable("HPET");

    if (table.len < 56) {
        return error.InvalidHPETTable;
    }

    // Generic Address Structure must describe MMIO.
    if (table[40] != 0 or table[42] != 0) {
        return error.UnsupportedAddressSpace;
    }

    const physicalAddress = std.mem.readInt(u64, table[44..52], .little);
    registers = try mmio.mapPage(physicalAddress);
    const capabilities = registers.read32(capabilitiesRegister);
    periodFs = registers.read32(capabilitiesRegister + 4);

    if (periodFs == 0 or periodFs > 100_000_000) {
        return error.InvalidCounterPeriod;
    }

    counterIs64Bit = capabilities & (1 << 13) != 0;

    // Disable HPET and legacy interrupt replacement.
    var configuration = registers.read32(configurationRegister);

    configuration &= ~(enableCounter | legacyReplacement);
    registers.write32(configurationRegister, configuration);

    // Disable comparator interrupts.
    const timerCount = ((capabilities >> 8) & 0x1f) + 1;

    for (0..timerCount) |timerIndex| {
        const offset = 0x100 + timerIndex * 0x20;
        const timerConfig = registers.read32(offset);

        registers.write32(offset, timerConfig & ~@as(u32, 1 << 2));
    }

    // Reset the main counter while it is stopped.
    registers.write32(counterRegister, 0);
    registers.write32(counterRegister + 4, 0);
    registers.write32(configurationRegister, configuration | enableCounter);

    initialized = true;
}

pub fn counter() u64 {
    if (!counterIs64Bit) {
        return registers.read32(counterRegister);
    }

    // Avoid inconsistent reads when the low word wraps.
    while (true) {
        const highBefore = registers.read32(counterRegister + 4);
        const low = registers.read32(counterRegister);
        const highAfter = registers.read32(counterRegister + 4);

        if (highBefore == highAfter) {
            return (@as(u64, highBefore) << 32) | low;
        }
    }
}

pub fn frequency() u64 {
    return 1_000_000_000_000_000 / periodFs;
}

pub fn waitMs(milliseconds: u32) !void {
    if (!initialized) {
        return error.NotInitialized;
    }

    const durationFs = @as(u64, milliseconds) * 1_000_000_000_000;
    const requiredTicks = durationFs / periodFs + @intFromBool(durationFs % periodFs != 0);

    if (!counterIs64Bit and requiredTicks > 0x7fff_ffff) {
        return error.DurationTooLong;
    }

    const startCounter = counter();
    var remainingPolls: usize = 50_000_000;

    while (remainingPolls > 0) : (remainingPolls -= 1) {
        const currentCounter = counter();
        const elapsedTicks: u64 = if (counterIs64Bit)
            currentCounter -% startCounter
        else
            @as(u32, @truncate(currentCounter)) -% @as(u32, @truncate(startCounter));

        if (elapsedTicks >= requiredTicks) {
            return;
        }

        asm volatile ("pause");
    }

    return error.HPETTimeout;
}
