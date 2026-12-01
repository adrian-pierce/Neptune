const std = @import("std");
const ELF = std.elf;
const boot = @import("boot_info");
const firmware = @import("firmware.zig");
const File = std.os.uefi.protocol.File;
const ELFHeader = ELF.Elf64.Ehdr;
const ELFProgramHeader = ELF.Elf64.Phdr;
const ELFRelocation = ELF.Elf64.Rela;
const pageSize = boot.pageSize;
const kernelAlignment = 0x200000;
const maxAddress = std.math.maxInt(u64);

pub const Kernel = struct { base: u64, size: u64, entry: u64 };

fn pageStart(address: u64) u64 {
    return address & ~(pageSize - 1);
}

fn pageEnd(segment: ELFProgramHeader) u64 {
    return pageStart(segment.vaddr + segment.memsz + (pageSize - 1));
}

fn fits(offset: u64, size: u64, limit: u64) bool {
    return offset <= limit and size <= limit - offset;
}

fn readAt(file: *File, offset: u64, buffer: []u8) void {
    file.setPosition(offset) catch firmware.fail("Kernel seek failed");
    const size = file.read(buffer) catch firmware.fail("Kernel read failed");

    if (size != buffer.len) firmware.fail("Kernel read failed");
}

fn loadedRange(programs: []const ELFProgramHeader, address: u64, length: u64, writable: bool) bool {
    for (programs) |segment| {
        if (segment.type != .LOAD or address < segment.vaddr) continue;
        if (writable and !segment.flags.W) continue;

        const offset = address - segment.vaddr;
        if (fits(offset, length, segment.memsz)) return true;
    }

    return false;
}

fn relocate(programs: []const ELFProgramHeader, dynamic: ELFProgramHeader, bias: u64) void {
    const ELFDynamicEntry = extern struct { tag: i64, value: u64 };

    if (dynamic.filesz > dynamic.memsz or dynamic.filesz % @sizeOf(ELFDynamicEntry) != 0 or !loadedRange(programs, dynamic.vaddr, dynamic.filesz, false)) {
        firmware.fail("Invalid dynamic segment");
    }

    const entries: [*]align(1) const ELFDynamicEntry = @ptrFromInt(bias + dynamic.vaddr);

    var RELAAddress: u64 = 0;
    var RELASize: u64 = 0;
    var RELAEntrySize: u64 = @sizeOf(ELFRelocation);
    var terminated = false;

    for (entries[0 .. dynamic.filesz / @sizeOf(ELFDynamicEntry)]) |item| {
        switch (item.tag) {
            ELF.DT_NULL => {
                terminated = true;
                break;
            },

            ELF.DT_RELA => RELAAddress = item.value,
            ELF.DT_RELASZ => RELASize = item.value,
            ELF.DT_RELAENT => RELAEntrySize = item.value,
            ELF.DT_NEEDED, ELF.DT_TEXTREL => firmware.fail("Unsupported ELF dynamic linking or relocation format"),

            ELF.DT_FLAGS => {
                if (item.value & 4 != 0) firmware.fail("Unsupported ELF dynamic linking or relocation format");
            },

            ELF.DT_PLTRELSZ, ELF.DT_REL...ELF.DT_RELENT, ELF.DT_JMPREL, ELF.DT_RELRSZ...ELF.DT_RELRENT => {
                if (item.value != 0) firmware.fail("Unsupported ELF dynamic linking or relocation format");
            },

            else => {},
        }
    }

    if (!terminated or RELAEntrySize != @sizeOf(ELFRelocation) or RELASize % @sizeOf(ELFRelocation) != 0 or
        (RELASize != 0 and !loadedRange(programs, RELAAddress, RELASize, false)))
    {
        firmware.fail("Invalid ELF relocation table");
    }

    if (RELASize == 0) return;

    const storage = firmware.allocatePool(RELASize);
    defer firmware.freePool(storage);

    const source: [*]const u8 = @ptrFromInt(bias + RELAAddress);

    @memcpy(storage, source[0..RELASize]);
    const relocations: []const ELFRelocation = std.mem.bytesAsSlice(ELFRelocation, storage);

    for (relocations) |relocation| {
        const kind = relocation.info.type;
        const symbol = relocation.info.sym;
        if (kind == 0 and symbol == 0) continue;

        const relative = kind == @backingInt(ELF.R_X86_64.RELATIVE) and symbol == 0;
        if (!relative or !loadedRange(programs, relocation.offset, @sizeOf(u64), true)) {
            firmware.fail("Unsupported relocation or non-writable relocation target");
        }

        const target: *align(1) u64 = @ptrFromInt(bias + relocation.offset);
        target.* = bias +% @as(u64, @bitCast(relocation.addend));
    }
}

fn readHeader(file: *File, maxSegments: usize) ELFHeader {
    var header: ELFHeader = undefined;
    readAt(file, 0, std.mem.asBytes(&header));

    if (!std.mem.eql(u8, &header.ident.magic, ELF.MAGIC) or
        header.ident.class != .@"64" or header.ident.data != .@"2LSB" or header.ident.version != 1 or
        header.type != .DYN or header.machine != .X86_64 or header.version != 1 or
        header.ehsize != @sizeOf(ELFHeader) or header.phentsize != @sizeOf(ELFProgramHeader) or
        header.phnum == 0 or header.phnum > maxSegments)
    {
        firmware.fail("Expected an x86-64 ELF PIE kernel");
    }

    return header;
}

const ImageLayout = struct {
    first: u64,
    size: u64,
    dynamic: ?ELFProgramHeader,
    RELRO: ?ELFProgramHeader,
};

fn inspectSegments(programs: []const ELFProgramHeader, entry: u64) ImageLayout {
    var first: u64 = maxAddress;
    var end: u64 = 0;
    var dynamic: ?ELFProgramHeader = null;
    var RELRO: ?ELFProgramHeader = null;
    var entryFound = false;

    for (programs, 0..) |segment, index| {
        switch (segment.type) {
            .INTERP, .TLS => firmware.fail("ELF interpreter and TLS are unsupported"),

            .GNU_STACK => {
                if (segment.flags.X) firmware.fail("Executable kernel stacks are unsupported");
            },

            .DYNAMIC => {
                if (dynamic != null) firmware.fail("Duplicate ELF dynamic segment");
                dynamic = segment;
            },

            .GNU_RELRO => {
                if (RELRO != null) firmware.fail("Duplicate RELRO segment");
                RELRO = segment;
            },

            .LOAD => {},

            else => {},
        }

        if (segment.type != .LOAD) continue;

        const flags: u32 = @bitCast(segment.flags);

        if (flags & ~@as(u32, 7) != 0 or (segment.flags.W and segment.flags.X) or
            segment.filesz > segment.memsz or
            !fits(segment.vaddr, segment.memsz, maxAddress - (pageSize - 1)) or
            !fits(segment.offset, segment.filesz, maxAddress))
        {
            firmware.fail("Invalid ELF load segment");
        }

        const alignment = segment.@"align";
        if (alignment > 1 and (alignment > kernelAlignment or !std.math.isPowerOfTwo(alignment) or
            segment.vaddr % alignment != segment.offset % alignment))
        {
            firmware.fail("Invalid ELF load segment alignment");
        }

        if (segment.memsz == 0) continue;

        for (programs[0..index]) |other| {
            if (other.type == .LOAD and other.memsz != 0 and
                pageStart(segment.vaddr) < pageEnd(other) and pageStart(other.vaddr) < pageEnd(segment))
            {
                firmware.fail("Overlapping ELF load pages");
            }
        }

        first = @min(first, segment.vaddr);
        end = @max(end, segment.vaddr + segment.memsz);

        if (segment.flags.X and entry >= segment.vaddr and entry - segment.vaddr < segment.memsz) {
            entryFound = true;
        }
    }

    if (!entryFound) firmware.fail("Missing ELF load segments or entry");

    first &= ~@as(u64, kernelAlignment - 1);

    const size = pageStart(end + (pageSize - 1)) - first;
    return .{ .first = first, .size = size, .dynamic = dynamic, .RELRO = RELRO };
}

fn allocateKernel(first: u64, size: u64) u64 {
    const lowestBase = @max(first, 0x1000000);
    const upperLimit = 0x40000000;

    if (lowestBase >= upperLimit or size > upperLimit - lowestBase) {
        firmware.fail("Kernel does not fit in the randomized load window");
    }

    const slotCount = (upperLimit - lowestBase - size) / kernelAlignment + 1;

    for (0..256) |_| {
        const slot = firmware.randomValue() % slotCount;
        const candidate = lowestBase + slot * kernelAlignment;
        return firmware.allocatePagesAt(candidate, size / pageSize) orelse continue;
    }

    firmware.fail("Could not allocate a randomized kernel address");
}

fn copySegments(file: *File, programs: []const ELFProgramHeader, bias: u64, memory: *boot.BootMemory) void {
    for (programs) |segment| {
        if (segment.type != .LOAD or segment.memsz == 0) continue;

        const start = pageStart(segment.vaddr);

        memory.segments[memory.segmentCount] = .{
            .address = bias + start,
            .size = pageEnd(segment) - start,
            .flags = @as(u32, @bitCast(segment.flags)),
        };

        memory.segmentCount += 1;

        if (segment.filesz != 0) {
            const target: [*]u8 = @ptrFromInt(bias + segment.vaddr);
            readAt(file, segment.offset, target[0..segment.filesz]);
        }
    }
}

pub fn load(file: *File, memory: *boot.BootMemory) Kernel {
    const header = readHeader(file, memory.segments.len);
    const tableSize = @as(usize, header.phnum) * @sizeOf(ELFProgramHeader);
    if (!fits(header.phoff, tableSize, maxAddress)) firmware.fail("Invalid ELF program table");

    const storage = firmware.allocatePool(tableSize);
    defer firmware.freePool(storage);

    readAt(file, header.phoff, storage);
    const programs: []const ELFProgramHeader = std.mem.bytesAsSlice(ELFProgramHeader, storage);

    const layout = inspectSegments(programs, header.entry);
    const base = allocateKernel(layout.first, layout.size);

    const bias = base - layout.first;

    copySegments(file, programs, bias, memory);

    if (layout.dynamic) |segment| relocate(programs, segment, bias);

    if (layout.RELRO) |segment| {
        if (segment.memsz != 0) {
            if (!loadedRange(programs, segment.vaddr, segment.memsz, false)) {
                firmware.fail("Invalid RELRO range");
            }

            const start = pageStart(segment.vaddr);
            memory.relroBase = bias + start;
            memory.relroSize = pageEnd(segment) - start;
        }
    }

    return .{ .base = base, .size = layout.size, .entry = bias + header.entry };
}
