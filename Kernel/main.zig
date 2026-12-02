const std = @import("std");
const boot = @import("boot_info");

const serial = @import("Runtime/serial.zig");
const diagnostics = @import("Runtime/diagnostics.zig");

const gdt = @import("CPU/gdt.zig");
const pic = @import("CPU/pic.zig");
const smp = @import("CPU/smp.zig");
const lapic = @import("CPU/lapic.zig");
const timer = @import("CPU/timer.zig");
const ioapic = @import("CPU/ioapic.zig");
const perCPU = @import("CPU/perCPU.zig");
const interrupts = @import("CPU/interrupts.zig");

const acpi = @import("ACPI/acpi.zig");
const madt = @import("ACPI/madt.zig");

const pmm = @import("Memory/pmm.zig");
const vmm = @import("Memory/vmm.zig");

pub const panic = std.debug.FullPanic(diagnostics.panic);

comptime {
    _ = @import("Runtime/memory.zig");
}

export fn kernelMain(info: *const boot.BootInfo, memory: *const boot.BootMemory) callconv(.c) noreturn {
    interrupts.disable();
    serial.init();

    const bootstrapProcessor = perCPU.register(0, true) catch unreachable;
    perCPU.activate(bootstrapProcessor, memory.stackBase + memory.stackSize);
    interrupts.init();

    diagnostics.require(pmm.init(info, memory), "PMM");
    diagnostics.require(vmm.init(memory), "VMM");
    initPlatform(info, memory);

    bootstrapProcessor.apicId = lapic.id();
    diagnostics.require(smp.init(), "SMP");
    diagnostics.require(smp.startAll(memory), "AP startup");
    printProcessors();

    interrupts.enable();
    serial.write("Welcome to Neptune!\n");

    while (true) asm volatile ("hlt");
}

fn initPlatform(info: *const boot.BootInfo, memory: *const boot.BootMemory) void {
    diagnostics.require(acpi.init(info, memory), "ACPI");
    diagnostics.require(madt.init(), "MADT");

    if (madt.legacyPIC) pic.disable();
    diagnostics.require(lapic.init(madt.localAPICAddress), "Local APIC");
    diagnostics.require(ioapic.init(madt.ioapics()), "I/O APIC");
    diagnostics.require(timer.init(1000), "Timer");
}

fn printProcessors() void {
    var buffer: [128]u8 = undefined;

    for (perCPU.processors()) |*processor| {
        serial.write(std.fmt.bufPrint(
            &buffer,
            "[SMP]: CPU={d}, APIC={d}, BSP={}, Online={}\n",
            .{
                processor.index,
                processor.apicId,
                processor.bootstrap,
                perCPU.isOnline(processor),
            },
        ) catch unreachable);
    }

    serial.write(std.fmt.bufPrint(
        &buffer,
        "[SMP]: {d}/{d} processors online\n",
        .{
            perCPU.onlineCount(),
            perCPU.processors().len,
        },
    ) catch unreachable);
}
