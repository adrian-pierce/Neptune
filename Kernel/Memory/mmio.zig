const vmm = @import("vmm.zig");
const paging = @import("paging.zig");
const msr = @import("../CPU/msr.zig");

const patRegister: u32 = 0x277;

pub const Region = struct {
    virtualAddress: usize,

    pub fn read32(self: Region, offset: usize) u32 {
        const register = self.registerPointer(offset);
        return register.*;
    }

    pub fn write32(self: Region, offset: usize, value: u32) void {
        const register = self.registerPointer(offset);
        register.* = value;
    }

    fn registerPointer(self: Region, offset: usize) *volatile u32 {
        if (offset > paging.pageSize - 4 or offset % 4 != 0) {
            @panic("Invalid MMIO register offset");
        }

        return @ptrFromInt(self.virtualAddress + offset);
    }
};

pub fn mapPage(physicalAddress: usize) !Region {
    if (!paging.isAligned(physicalAddress)) {
        return error.UnalignedAddress;
    }

    // PCD=1, PWT=1, PAT=0 selects PAT entry 3.
    const pat = msr.read(patRegister);
    const memoryType = (pat >> 24) & 0xff;

    if (memoryType != 0) {
        return error.UnsupportedPATConfiguration;
    }

    if (physicalAddress > 0xfffff000) {
        return error.InvalidPhysicalAddress;
    }

    const virtualAddress = vmm.mmioBase + physicalAddress;
    try vmm.mapMMIO(virtualAddress, physicalAddress);

    return .{
        .virtualAddress = virtualAddress,
    };
}
