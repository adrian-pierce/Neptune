const std = @import("std");
const boot = @import("boot_info");
const CPU = @import("cpu.zig");
const firmware = @import("firmware.zig");
const ELFLoader = @import("elf.zig");
const UEFI = std.os.uefi;

pub const EfiMain = CPU.EFIEntry;

comptime {
    @export(&EfiMain, .{ .name = "EfiMain" });
}

export fn bootMain(image: UEFI.Handle, systemTable: *UEFI.tables.SystemTable) callconv(.c) noreturn {
    firmware.init(image, systemTable);

    const memory: *boot.BootMemory = @ptrFromInt(firmware.allocatePages(1));
    memory.magic = boot.memoryMagic;
    memory.physicalBase = boot.physicalBase;

    firmware.log(.INFO, "Loading 'neptune-Lovelace'");
    const kernel = loadKernelFromBootVolume(memory);

    const info: *boot.BootInfo = @ptrFromInt(firmware.allocatePages(1));
    info.magic = boot.bootMagic;
    info.version = boot.infoVersion;
    info.size = @sizeOf(boot.BootInfo);
    info.kernelBase = kernel.base;
    info.kernelSize = kernel.size;
    firmware.collectInfo(info);

    const stackPages = 16;
    memory.stackBase = firmware.allocatePages(stackPages);
    memory.stackSize = stackPages * boot.pageSize;

    const stackTop = memory.stackBase + memory.stackSize;

    firmware.prepareMemory(memory);
    firmware.log(.INFO, "Jumping to kernel...");
    firmware.exit(info);

    CPU.neptuneEnterKernel(kernel.entry, info, stackTop, memory);
}

fn loadKernelFromBootVolume(memory: *boot.BootMemory) ELFLoader.Kernel {
    const root = firmware.openBootVolume();
    defer root.close() catch {};

    const path = std.unicode.utf8ToUtf16LeStringLiteral("\\neptune-Lovelace");
    const file = root.open(path, .read, .{}) catch firmware.fail("Could not open neptune-Lovelace");
    defer file.close() catch {};

    return ELFLoader.load(file, memory);
}
