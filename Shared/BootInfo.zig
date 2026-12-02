const std = @import("std");

pub const pageSize: u64 = 4096;

pub const BootInfo = extern struct {
    magic: u64,
    version: u32,
    size: u32,

    memoryMapAddress: u64,
    memoryMapSize: u64,
    memoryMapDescriptorSize: u64,
    memoryMapDescriptorVersion: u32,

    kernelBase: u64,
    kernelSize: u64,

    framebufferAddress: u64,
    framebufferSize: u64,
    framebufferWidth: u32,
    framebufferHeight: u32,
    framebufferPitch: u32,
    framebufferFormat: u32,

    rsdpAddress: u64,
    smbiosAddress: u64,
};
pub const infoVersion = 1;
pub const bootMagic: u64 = 0x4e455054554e4500;

pub const KernelSegment = extern struct {
    address: u64,
    size: u64,
    flags: u64,
};

pub const BootMemory = extern struct {
    magic: u64,
    physicalBase: u64,
    physicalLimit: u64,
    root: u64,
    stackBase: u64,
    stackSize: u64,
    segmentCount: u64,
    relroBase: u64,
    relroSize: u64,
    segments: [128]KernelSegment,
    pmmBitmapBase: u64,
    pmmBitmapSize: u64,
    trampolineBase: u64,
};

pub const memoryMagic: u64 = 0x4e45504d454d0001;
pub const physicalBase: u64 = 0xffff800000000000;

comptime {
    if (@sizeOf(BootInfo) != 112 or @alignOf(BootInfo) != 8) {
        @compileError("BootInfo ABI changed");
    }

    if (@offsetOf(BootMemory, "root") != 24 or @sizeOf(BootMemory) != 3168 or @sizeOf(BootMemory) > pageSize) {
        @compileError("BootMemory ABI changed");
    }
}

pub fn bitmapStorageSize(frameCount: usize) usize {
    const wordBits = @bitSizeOf(u64);
    const wordCount = frameCount / wordBits + @intFromBool(frameCount % wordBits != 0);
    return wordCount * @sizeOf(u64) * 2;
}

pub const MemoryDescriptor = struct {
    pub const minimumSize = 40;
    pub const conventionalMemory = 7;

    kind: u32,
    address: u64,
    pageCount: u64,

    pub fn read(bytes: *const [minimumSize]u8) MemoryDescriptor {
        return .{
            .kind = std.mem.readInt(u32, bytes[0..4], .little),
            .address = std.mem.readInt(u64, bytes[8..16], .little),
            .pageCount = std.mem.readInt(u64, bytes[24..32], .little),
        };
    }

    pub fn isRam(self: MemoryDescriptor) bool {
        const kind = self.kind;
        return (kind >= 1 and kind <= conventionalMemory) or kind == 9 or kind == 10 or kind == 14;
    }
};
