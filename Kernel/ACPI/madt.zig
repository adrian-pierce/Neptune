const std = @import("std");
const acpi = @import("acpi.zig");

pub const Processor = struct {
    processorId: u32,
    apicId: u32,
    enabled: bool,
    onlineCapable: bool,
    x2apic: bool,
};

pub const IOAPIC = struct {
    apicId: u8,
    physicalAddress: u64,
    gsiBase: u32,
};

pub const InterruptOverride = struct {
    bus: u8,
    source: u8,
    gsi: u32,
    flags: u16,
};

const maximumProcessors = 256;
const maximumIOAPICs = 16;
const maximumOverrides = 32;

var processorList: [maximumProcessors]Processor = undefined;
var ioapicList: [maximumIOAPICs]IOAPIC = undefined;
var overrideList: [maximumOverrides]InterruptOverride = undefined;

var processorCount: usize = 0;
var ioapicCount: usize = 0;
var overrideCount: usize = 0;

pub var localAPICAddress: u64 = 0;
pub var legacyPIC: bool = false;

var initialized: bool = false;

pub fn processors() []const Processor {
    return processorList[0..processorCount];
}

pub fn ioapics() []const IOAPIC {
    return ioapicList[0..ioapicCount];
}

pub fn overrides() []const InterruptOverride {
    return overrideList[0..overrideCount];
}

fn addProcessor(processor: Processor) !void {
    if (processorCount >= processorList.len) {
        return error.TooManyProcessors;
    }

    processorList[processorCount] = processor;
    processorCount += 1;
}

pub fn init() !void {
    if (initialized) {
        return error.AlreadyInitialized;
    }

    const table = try acpi.findTable("APIC");
    if (table.len < 44) {
        return error.InvalidMADT;
    }

    processorCount = 0;
    ioapicCount = 0;
    overrideCount = 0;

    localAPICAddress = std.mem.readInt(u32, table[36..40], .little);
    const flags = std.mem.readInt(u32, table[40..44], .little);
    legacyPIC = flags & 1 != 0;
    var recordOffset: usize = 44;

    while (recordOffset < table.len) {
        if (table.len - recordOffset < 2) {
            return error.TruncatedMADTRecord;
        }

        const recordLength = table[recordOffset + 1];
        if (recordLength < 2 or recordLength > table.len - recordOffset) {
            return error.InvalidMADTRecordLength;
        }

        const record = table[recordOffset..][0..recordLength];
        try parseRecord(record);

        recordOffset += recordLength;
    }

    initialized = true;
}

fn parseRecord(record: []const u8) !void {
    switch (record[0]) {
        // Processor Local APIC
        0 => {
            if (record.len < 8) {
                return error.InvalidMADTRecord;
            }

            const flags = std.mem.readInt(u32, record[4..8], .little);
            try addProcessor(.{
                .processorId = record[2],
                .apicId = record[3],
                .enabled = flags & 1 != 0,
                .onlineCapable = flags & 2 != 0,
                .x2apic = false,
            });
        },

        // I/O APIC
        1 => {
            if (record.len < 12) {
                return error.InvalidMADTRecord;
            }

            if (ioapicCount >= ioapicList.len) {
                return error.TooManyIOAPICs;
            }

            ioapicList[ioapicCount] = .{
                .apicId = record[2],
                .physicalAddress = std.mem.readInt(u32, record[4..8], .little),
                .gsiBase = std.mem.readInt(u32, record[8..12], .little),
            };

            ioapicCount += 1;
        },

        // Interrupt Source Override
        2 => {
            if (record.len < 10) {
                return error.InvalidMADTRecord;
            }

            if (overrideCount >= overrideList.len) {
                return error.TooManyOverrides;
            }

            overrideList[overrideCount] = .{
                .bus = record[2],
                .source = record[3],
                .gsi = std.mem.readInt(u32, record[4..8], .little),
                .flags = std.mem.readInt(u16, record[8..10], .little),
            };

            overrideCount += 1;
        },

        // Local APIC Address Override
        5 => {
            if (record.len < 12) {
                return error.InvalidMADTRecord;
            }

            localAPICAddress = std.mem.readInt(u64, record[4..12], .little);
        },

        // Processor Local x2APIC
        9 => {
            if (record.len < 16) {
                return error.InvalidMADTRecord;
            }

            const flags = std.mem.readInt(u32, record[8..12], .little);
            try addProcessor(.{
                .processorId = std.mem.readInt(u32, record[12..16], .little),
                .apicId = std.mem.readInt(u32, record[4..8], .little),
                .enabled = flags & 1 != 0,
                .onlineCapable = flags & 2 != 0,
                .x2apic = true,
            });
        },

        else => {},
    }
}
