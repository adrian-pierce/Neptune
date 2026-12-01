const std = @import("std");
const boot = @import("boot_info");

pub const headerSize: usize = 36;
const maximumTableSize: usize = 16 * 1024 * 1024;

var physicalLimit: usize = 0;

var rootTable: []const u8 = undefined;
var entrySize: usize = 0;

var initialized: bool = false;

fn physicalSlice(physicalAddress: usize, length: usize) ![]const u8 {
    if (physicalAddress == 0 or physicalAddress >= physicalLimit or length > physicalLimit - physicalAddress) {
        return error.InvalidPhysicalAddress;
    }

    const pointer: [*]const u8 = @ptrFromInt(boot.physicalBase + physicalAddress);
    return pointer[0..length];
}

fn validateChecksum(bytes: []const u8) bool {
    var checksum: u8 = 0;
    for (bytes) |byte| {
        checksum +%= byte;
    }

    return checksum == 0;
}

fn readTable(physicalAddress: usize) ![]const u8 {
    const header = try physicalSlice(physicalAddress, headerSize);
    const tableLength = std.mem.readInt(u32, header[4..8], .little);

    if (tableLength < headerSize or tableLength > maximumTableSize) {
        return error.InvalidTableLength;
    }

    const table = try physicalSlice(physicalAddress, tableLength);
    if (!validateChecksum(table)) {
        return error.InvalidTableChecksum;
    }

    return table;
}

pub fn init(info: *const boot.BootInfo, memory: *const boot.BootMemory) !void {
    if (initialized) {
        return error.AlreadyInitialized;
    }

    if (memory.physicalBase != boot.physicalBase) return error.InvalidPhysicalBase;
    physicalLimit = memory.physicalLimit;

    if (info.rsdpAddress == 0) {
        return error.RSDPNotFound;
    }

    const rsdp = try physicalSlice(info.rsdpAddress, 20);
    if (!std.mem.eql(u8, rsdp[0..8], "RSD PTR ")) {
        return error.InvalidRSDPSignature;
    }

    if (!validateChecksum(rsdp)) {
        return error.InvalidRSDPChecksum;
    }

    const revision = rsdp[15];
    const rsdtAddress = std.mem.readInt(u32, rsdp[16..20], .little);
    var xsdtAddress: u64 = 0;

    if (revision >= 2) {
        const extendedHeader = try physicalSlice(info.rsdpAddress, 36);
        const rsdpLength = std.mem.readInt(u32, extendedHeader[20..24], .little);

        if (rsdpLength < 36 or rsdpLength > 4096) {
            return error.InvalidRSDPLength;
        }

        const extendedRSDP = try physicalSlice(info.rsdpAddress, rsdpLength);
        if (!validateChecksum(extendedRSDP)) {
            return error.InvalidExtendedChecksum;
        }

        xsdtAddress = std.mem.readInt(u64, extendedRSDP[24..32], .little);
    }

    const useXSDT = xsdtAddress != 0;
    const table = try readTable(if (useXSDT) xsdtAddress else rsdtAddress);
    const signature = if (useXSDT) "XSDT" else "RSDT";
    const addressSize: usize = if (useXSDT) 8 else 4;

    if (!std.mem.eql(u8, table[0..4], signature)) {
        return if (useXSDT) error.InvalidXSDT else error.InvalidRSDT;
    }
    if ((table.len - headerSize) % addressSize != 0) return error.InvalidRootTable;

    rootTable = table;
    entrySize = addressSize;
    initialized = true;
}

pub fn findTable(signature: *const [4]u8) ![]const u8 {
    if (!initialized) {
        return error.NotInitialized;
    }

    var entryOffset: usize = headerSize;
    while (entryOffset < rootTable.len) : (entryOffset += entrySize) {
        const tableAddress: usize = if (entrySize == 8)
            std.mem.readInt(u64, rootTable[entryOffset..][0..8], .little)
        else
            std.mem.readInt(u32, rootTable[entryOffset..][0..4], .little);

        if (tableAddress == 0) {
            continue;
        }

        const header = try physicalSlice(tableAddress, headerSize);
        if (std.mem.eql(u8, header[0..4], signature)) {
            return readTable(tableAddress);
        }
    }

    return error.TableNotFound;
}
