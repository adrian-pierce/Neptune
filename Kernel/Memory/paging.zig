pub const pageSize: usize = @import("boot_info").pageSize;
pub const entriesPerTable: usize = 512;

pub const PageTable = [entriesPerTable]u64;
pub const addressMask: u64 = 0x000f_ffff_ffff_f000;

pub const present: u64 = 1 << 0;
pub const writable: u64 = 1 << 1;
pub const writeThrough: u64 = 1 << 3;
pub const cacheDisable: u64 = 1 << 4;
pub const hugePage: u64 = 1 << 7;
pub const noExecute: u64 = 1 << 63;

pub const largePageSize: usize = 2 * 1024 * 1024;

pub const owned: u64 = 1 << 9;

pub const branchShifts = [_]u6{ 39, 30, 21 };
pub const leafShift: u6 = 12;

pub fn index(address: usize, shift: u6) usize {
    return (address >> shift) & (entriesPerTable - 1);
}

pub fn resolve(entry: u64, address: usize, shift: u6) usize {
    const offsetMask = (@as(usize, 1) << shift) - 1;
    return (physicalAddress(entry) & ~offsetMask) | (address & offsetMask);
}

pub fn isPresent(entry: u64) bool {
    return (entry & present) != 0;
}

pub fn isHugePage(entry: u64) bool {
    return (entry & hugePage) != 0;
}

pub fn physicalAddress(entry: u64) usize {
    return @intCast(entry & addressMask);
}

pub fn isAligned(address: usize) bool {
    return address % pageSize == 0;
}

pub fn isCanonical(address: usize) bool {
    return address >> 47 == 0 or address >> 47 == 0x1ffff;
}
