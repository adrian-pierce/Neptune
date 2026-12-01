const boot = @import("boot_info");
const bitmap = @import("bitmap.zig");
const Spinlock = @import("../CPU/spinlock.zig").Spinlock;

pub const pageSize: usize = boot.pageSize;
const fullWord: u64 = ~@as(u64, 0);

const MemoryDescriptor = boot.MemoryDescriptor;

var usedBitmap: []u64 = undefined;
var allocatedBitmap: []u64 = undefined;
var allocatorLock: Spinlock = .{};

var totalFrames: usize = 0;
var freeFrames: usize = 0;

var searchWordIndex: usize = 0;
var initialized: bool = false;
pub fn init(info: *const boot.BootInfo, memory: *const boot.BootMemory) !void {
    allocatorLock.lock();
    defer allocatorLock.unlock();

    if (initialized) return error.AlreadyInitialized;

    if (info.magic != boot.bootMagic or info.version != boot.infoVersion or info.size != @sizeOf(boot.BootInfo)) {
        return error.InvalidBootInfo;
    }

    if (memory.magic != boot.memoryMagic or memory.physicalBase != boot.physicalBase) {
        return error.InvalidBootMemory;
    }

    if (info.memoryMapDescriptorVersion != 1 or info.memoryMapDescriptorSize < MemoryDescriptor.minimumSize or info.memoryMapSize == 0 or info.memoryMapSize % info.memoryMapDescriptorSize != 0) {
        return error.InvalidMemoryMap;
    }

    if (memory.pmmBitmapBase == 0 or memory.pmmBitmapBase % boot.pageSize != 0 or memory.pmmBitmapSize == 0 or memory.pmmBitmapSize % boot.pageSize != 0) {
        return error.InvalidBitmapStorage;
    }

    if (memory.physicalLimit % boot.pageSize != 0) {
        return error.InvalidPhysicalLimit;
    }

    const bitmapVirtualAddress = try physicalToVirtual(memory, memory.pmmBitmapBase, memory.pmmBitmapSize);
    const bitmapPointer: [*]u64 = @ptrFromInt(bitmapVirtualAddress);
    const bitmapStorage = bitmapPointer[0 .. memory.pmmBitmapSize / @sizeOf(u64)];
    const frameCount = memory.physicalLimit / boot.pageSize;
    const mapVirtualAddress = try physicalToVirtual(memory, info.memoryMapAddress, info.memoryMapSize);
    const mapPointer: [*]const u8 = @ptrFromInt(mapVirtualAddress);
    const memoryMap = mapPointer[0..info.memoryMapSize];

    try initBitmaps(bitmapStorage, frameCount);
    var descriptorOffset: usize = 0;

    while (descriptorOffset < memoryMap.len) : (descriptorOffset += info.memoryMapDescriptorSize) {
        const descriptor = MemoryDescriptor.read(memoryMap[descriptorOffset..][0..MemoryDescriptor.minimumSize]);
        if (descriptor.kind == MemoryDescriptor.conventionalMemory) {
            try addUsableRegion(descriptor.address, descriptor.pageCount);
        }
    }

    initialized = true;
}

fn physicalToVirtual(memory: *const boot.BootMemory, physicalAddress: u64, size: u64) !u64 {
    if (physicalAddress >= memory.physicalLimit or size > memory.physicalLimit - physicalAddress) {
        return error.AddressOutsidePhysicalMap;
    }

    return memory.physicalBase + physicalAddress;
}

fn initBitmaps(storage: []u64, frameCount: usize) !void {
    if (frameCount == 0 or frameCount > @as(usize, ~@as(usize, 0)) / pageSize) {
        return error.InvalidFrameCount;
    }

    const wordCount = boot.bitmapStorageSize(frameCount) / (2 * @sizeOf(u64));
    if (storage.len < wordCount * 2) {
        return error.InsufficientStorage;
    }

    usedBitmap = storage[0..wordCount];
    allocatedBitmap = storage[wordCount..][0..wordCount];

    // Initially, all frames are reserved
    @memset(usedBitmap, fullWord);
    @memset(allocatedBitmap, 0);

    totalFrames = frameCount;
    freeFrames = 0;
    searchWordIndex = 0;
}

fn addUsableRegion(physicalAddress: usize, pageCount: usize) !void {
    if (physicalAddress % pageSize != 0) {
        return error.UnalignedAddress;
    }

    const firstFrame = physicalAddress / pageSize;
    if (firstFrame > totalFrames or pageCount > totalFrames - firstFrame) {
        return error.InvalidRegion;
    }

    const endFrame = firstFrame + pageCount;
    for (firstFrame..endFrame) |frameIndex| {
        if (frameIndex == 0) {
            continue;
        }

        if (bitmap.isSet(usedBitmap, frameIndex)) {
            bitmap.clear(usedBitmap, frameIndex);
            freeFrames += 1;
        }
    }
}

pub fn allocateFrame() ?usize {
    allocatorLock.lock();
    defer allocatorLock.unlock();

    if (!initialized or freeFrames == 0) {
        return null;
    }

    var wordIndex = searchWordIndex;
    while (wordIndex < usedBitmap.len) : (wordIndex += 1) {
        const bitOffset = bitmap.findFirstClear(usedBitmap[wordIndex]) orelse continue;
        const frameIndex = wordIndex * 64 + bitOffset;

        if (frameIndex >= totalFrames) {
            return null;
        }

        bitmap.set(usedBitmap, frameIndex);
        bitmap.set(allocatedBitmap, frameIndex);

        freeFrames -= 1;
        searchWordIndex = wordIndex;

        if (usedBitmap[wordIndex] == fullWord) {
            searchWordIndex += 1;
        }

        return frameIndex * pageSize;
    }

    return null;
}

// Release a previously allocated physical frame
pub fn freeAllocatedFrame(physicalAddress: usize) !void {
    allocatorLock.lock();
    defer allocatorLock.unlock();

    if (!initialized) {
        return error.NotInitialized;
    }

    if (physicalAddress % pageSize != 0) {
        return error.UnalignedAddress;
    }

    const frameIndex = physicalAddress / pageSize;
    if (frameIndex >= totalFrames) {
        return error.InvalidAddress;
    }

    if (!bitmap.isSet(allocatedBitmap, frameIndex)) {
        return error.NotAllocated;
    }

    bitmap.clear(usedBitmap, frameIndex);
    bitmap.clear(allocatedBitmap, frameIndex);

    freeFrames += 1;
    const wordIndex = frameIndex / 64;
    searchWordIndex = @min(searchWordIndex, wordIndex);
}

// Return available physical memory in bytes (not a frame count).
pub fn listAvailableFrames() usize {
    allocatorLock.lock();
    defer allocatorLock.unlock();

    return if (initialized) freeFrames * pageSize else 0;
}

// Return the tracked physical address span in bytes
pub fn listMemoryCapacity() usize {
    allocatorLock.lock();
    defer allocatorLock.unlock();

    return if (initialized) totalFrames * pageSize else 0;
}
