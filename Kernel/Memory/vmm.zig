const diagnostics = @import("../Runtime/diagnostics.zig");
const boot = @import("boot_info");
const paging = @import("paging.zig");
const tlb = @import("../CPU/tlb.zig");
const pmm = @import("pmm.zig");
const Spinlock = @import("../CPU/spinlock.zig").Spinlock;

pub const mappingBase: usize = 0xffffc00000000000;
pub const mappingLimit: usize = 0xffffc08000000000;

pub const mmioBase: usize = 0xffffc08000000000;
pub const mmioLimit: usize = 0xffffc10000000000;

var rootTable: *paging.PageTable = undefined;
var physicalLimit: usize = 0;
var initialized: bool = false;
var vmmLock: Spinlock = .{};

const MappingKind = enum {
    ram,
    mmio,
};

const TableChange = struct {
    entry: *u64,
    previousValue: u64,
    physicalAddress: usize,
};

const MappingTransaction = struct {
    changes: [3]TableChange = undefined,
    changeCount: usize = 0,

    fn record(self: *MappingTransaction, entry: *u64, physicalAddress: usize) void {
        self.changes[self.changeCount] = .{
            .entry = entry,
            .previousValue = entry.*,
            .physicalAddress = physicalAddress,
        };

        self.changeCount += 1;
    }

    fn rollback(self: *MappingTransaction) void {
        if (self.changeCount == 0) {
            return;
        }

        // Restore entries in reverse order.
        var index = self.changeCount;
        while (index > 0) {
            index -= 1;
            const change = self.changes[index];
            change.entry.* = change.previousValue;
        }

        tlb.flushAll();

        // Only reclaim memory after invalidation.
        while (self.changeCount > 0) {
            self.changeCount -= 1;
            const change = self.changes[self.changeCount];

            releaseTable(change.physicalAddress);
        }
    }
};

pub fn init(memory: *const boot.BootMemory) !void {
    vmmLock.lock();
    defer vmmLock.unlock();

    if (initialized) {
        return error.AlreadyInitialized;
    }

    if (memory.magic != boot.memoryMagic) {
        return error.InvalidBootMemory;
    }

    if (memory.physicalBase != boot.physicalBase) {
        return error.InvalidPhysicalBase;
    }

    physicalLimit = memory.physicalLimit;
    if (tlb.readRoot() & paging.addressMask != memory.root) {
        return error.UnexpectedPageTableRoot;
    }

    rootTable = try getTable(memory.root);

    if (rootTable[paging.index(mappingBase, 39)] != 0) {
        return error.MappingRegionOccupied;
    }

    initialized = true;
}

fn getTable(address: usize) !*paging.PageTable {
    if (!paging.isAligned(address)) {
        return error.UnalignedAddress;
    }

    if (address >= physicalLimit or paging.pageSize > physicalLimit - address) {
        return error.AddressOutsidePhysicalMap;
    }

    return @ptrFromInt(boot.physicalBase + address);
}

fn releaseTable(address: usize) void {
    diagnostics.require(pmm.freeAllocatedFrame(address), "Page table release");
}

fn getOrCreateTable(entry: *u64, transaction: *MappingTransaction) !*paging.PageTable {
    if (paging.isPresent(entry.*)) {
        if (paging.isHugePage(entry.*)) return error.HugePageConflict;
        return getTable(paging.physicalAddress(entry.*));
    }

    const address = pmm.allocateFrame() orelse return error.OutOfMemory;
    errdefer releaseTable(address);
    const table = try getTable(address);
    @memset(table, 0);

    transaction.record(entry, address);
    entry.* = address | paging.present | paging.writable | paging.owned;
    return table;
}

fn isMappingAddress(address: usize) bool {
    return address >= mappingBase and address < mappingLimit;
}

fn mapInternal(virtualAddress: usize, physicalAddress: usize, flags: u64, mappingKind: MappingKind) !void {
    vmmLock.lock();
    defer vmmLock.unlock();

    if (!initialized) {
        return error.NotInitialized;
    }

    const validVirtualAddress = switch (mappingKind) {
        .ram => isMappingAddress(virtualAddress),
        .mmio => virtualAddress >= mmioBase and virtualAddress < mmioLimit,
    };

    if (!validVirtualAddress) {
        return error.InvalidVirtualAddress;
    }

    if (!paging.isAligned(virtualAddress) or !paging.isAligned(physicalAddress)) {
        return error.UnalignedAddress;
    }

    switch (mappingKind) {
        .ram => {
            if (physicalAddress >= physicalLimit or paging.pageSize > physicalLimit - physicalAddress) {
                return error.InvalidPhysicalAddress;
            }
        },

        .mmio => {
            // Initially support 32-bit MMIO addresses.
            if (physicalAddress > 0xfffff000) {
                return error.InvalidPhysicalAddress;
            }

            // Avoid conflicting cache attributes with
            // existing bootloader huge-page mappings.
            const mappedPhysicalLimit = (physicalLimit + paging.largePageSize - 1) & ~(paging.largePageSize - 1);

            if (physicalAddress < mappedPhysicalLimit) {
                return error.MMIOAliasConflict;
            }
        },
    }

    const allowedFlags = paging.writable | paging.writeThrough | paging.cacheDisable | paging.noExecute;
    if (flags & ~allowedFlags != 0) {
        return error.InvalidFlags;
    }

    var transaction: MappingTransaction = .{};
    errdefer transaction.rollback();

    var table = rootTable;
    for (paging.branchShifts) |shift| {
        table = try getOrCreateTable(&table[paging.index(virtualAddress, shift)], &transaction);
    }
    const entry = &table[paging.index(virtualAddress, paging.leafShift)];

    if (paging.isPresent(entry.*)) {
        return error.AlreadyMapped;
    }

    entry.* = physicalAddress | flags | paging.present;
    tlb.flushAll();
}

pub fn map(virtualAddress: usize, physicalAddress: usize, flags: u64) !void {
    try mapInternal(virtualAddress, physicalAddress, flags, .ram);
}

pub fn mapMMIO(virtualAddress: usize, physicalAddress: usize) !void {
    try mapInternal(virtualAddress, physicalAddress, paging.writable | paging.cacheDisable | paging.writeThrough | paging.noExecute, .mmio);
}

fn isTableEmpty(table: *const paging.PageTable) bool {
    for (table) |entry| {
        if (entry != 0) {
            return false;
        }
    }

    return true;
}

// The caller already validated this table during the page-table walk.
// Reclaim only PMM-owned paging structures, never bootloader tables.
fn reclaimTable(parentEntry: *u64, table: *const paging.PageTable) bool {
    if (!paging.isPresent(parentEntry.*) or
        paging.isHugePage(parentEntry.*) or
        parentEntry.* & paging.owned == 0 or
        !isTableEmpty(table))
    {
        return false;
    }

    const tableAddress = paging.physicalAddress(parentEntry.*);
    parentEntry.* = 0;
    tlb.flushAll();
    releaseTable(tableAddress);
    return true;
}

pub fn translate(virtualAddress: usize) ?usize {
    vmmLock.lock();
    defer vmmLock.unlock();

    if (!initialized or !paging.isCanonical(virtualAddress)) {
        return null;
    }

    var table = rootTable;
    for (paging.branchShifts) |shift| {
        const entry = table[paging.index(virtualAddress, shift)];
        if (!paging.isPresent(entry)) return null;

        if (paging.isHugePage(entry)) {
            if (shift == paging.branchShifts[0]) return null;
            return paging.resolve(entry, virtualAddress, shift);
        }

        table = getTable(paging.physicalAddress(entry)) catch return null;
    }

    const entry = table[paging.index(virtualAddress, paging.leafShift)];
    if (!paging.isPresent(entry)) return null;
    return paging.resolve(entry, virtualAddress, paging.leafShift);
}

pub fn isMapped(virtualAddress: usize) bool {
    return translate(virtualAddress) != null;
}

pub fn unmap(virtualAddress: usize) !usize {
    vmmLock.lock();
    defer vmmLock.unlock();

    if (!initialized) {
        return error.NotInitialized;
    }

    if (!isMappingAddress(virtualAddress)) {
        return error.InvalidVirtualAddress;
    }

    if (!paging.isAligned(virtualAddress)) {
        return error.UnalignedAddress;
    }

    var parents: [paging.branchShifts.len]*u64 = undefined;
    var tables: [paging.branchShifts.len]*paging.PageTable = undefined;
    var table = rootTable;
    for (paging.branchShifts, &parents, &tables) |shift, *parent, *child| {
        const entry = &table[paging.index(virtualAddress, shift)];
        if (!paging.isPresent(entry.*)) return error.NotMapped;
        if (paging.isHugePage(entry.*)) return error.HugePageConflict;

        table = try getTable(paging.physicalAddress(entry.*));
        parent.* = entry;
        child.* = table;
    }

    const entry = &table[paging.index(virtualAddress, paging.leafShift)];
    if (!paging.isPresent(entry.*)) return error.NotMapped;

    const physicalAddress = paging.physicalAddress(entry.*);
    entry.* = 0;
    tlb.flushAll();

    var remaining = parents.len;
    while (remaining > 0) {
        remaining -= 1;
        if (!reclaimTable(parents[remaining], tables[remaining])) break;
    }

    return physicalAddress;
}
