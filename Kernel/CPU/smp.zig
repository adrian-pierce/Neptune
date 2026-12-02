const std = @import("std");
const boot = @import("boot_info");

const madt = @import("../ACPI/madt.zig");
const hpet = @import("../ACPI/hpet.zig");

const msr = @import("msr.zig");
const tlb = @import("tlb.zig");
const pit = @import("pit.zig");
const lapic = @import("lapic.zig");
const timer = @import("timer.zig");
const percpu = @import("perCPU.zig");
const interrupts = @import("interrupts.zig");

extern var apTrampoline: [4096]u8;
const trampolineSize: usize = 4096;
const kernelStackSize: usize = 32 * 1024;
const patRegister: u32 = 0x277;

var kernelStacks: [percpu.maximumProcessors][kernelStackSize]u8 align(4096) = undefined;

var bootstrapPAT: u64 = 0;
var startupComplete: bool = false;

var initialized: bool = false;

pub fn init() !void {
    if (initialized) {
        return error.AlreadyInitialized;
    }

    const bootstrapAPICId = lapic.id();
    const bootstrapProcessor = percpu.current();

    if (bootstrapProcessor.apicId != bootstrapAPICId) {
        return error.BootstrapAPICMismatch;
    }

    var bootstrapFound = false;
    for (madt.processors()) |processor| {
        if (!processor.enabled) {
            continue;
        }

        if (processor.apicId == bootstrapAPICId) {
            bootstrapFound = true;
            continue;
        }

        if (processor.apicId > 255) {
            return error.X2APICUnsupported;
        }

        _ = try percpu.register(processor.apicId, false);
    }

    if (!bootstrapFound) {
        return error.BootstrapProcessorNotFound;
    }

    percpu.markOnline(bootstrapProcessor);
    initialized = true;
}

fn prepareTrampoline(memory: *const boot.BootMemory) !*[trampolineSize]u8 {
    const address = memory.trampolineBase;

    if (address == 0 or address >= 0x100000 or address % trampolineSize != 0) {
        return error.InvalidTrampolineAddress;
    }

    // CR3 must be loadable from 32-bit protected mode.
    if (memory.root > 0xffff_f000 or memory.root % 4096 != 0) {
        return error.UnsupportedPageTableRoot;
    }

    if (memory.root != tlb.readRoot()) {
        return error.PageTableRootMismatch;
    }

    const trampoline: *[trampolineSize]u8 = @ptrFromInt(address);
    @memcpy(trampoline, &apTrampoline);

    // Physical PML4 address.
    std.mem.writeInt(u64, trampoline[0x800..0x808], memory.root, .little);

    // Temporary GDT physical address.
    std.mem.writeInt(u32, trampoline[0x81a..0x81e], @intCast(address + 0x840), .little);

    // Protected-mode entry address.
    std.mem.writeInt(u32, trampoline[0x820..0x824], @intCast(address + 0x100), .little);

    // Long-mode entry address.
    std.mem.writeInt(u32, trampoline[0x828..0x82c], @intCast(address + 0x200), .little);

    // Zig AP entry point.
    std.mem.writeInt(u64, trampoline[0x838..0x840], @intFromPtr(&apEntry), .little);

    return trampoline;
}

fn prepareProcessor(trampoline: *[trampolineSize]u8, processor: *percpu.Processor) void {
    const stack = &kernelStacks[processor.index];

    processor.kernelStackTop = @intFromPtr(stack) + stack.len;
    std.mem.writeInt(u64, trampoline[0x808..0x810], processor.kernelStackTop, .little);
    std.mem.writeInt(u64, trampoline[0x810..0x818], @intFromPtr(processor), .little);

    // Publish parameters before sending the startup IPI.
    asm volatile ("mfence" ::: .{ .memory = true });
}

fn delayMs(milliseconds: u32) !void {
    switch (timer.clockSource()) {
        .hpet => try hpet.waitMs(milliseconds),
        .pit => try pit.waitMs(milliseconds),
    }
}

fn startProcessor(processor: *percpu.Processor, trampoline: *[trampolineSize]u8, startupVector: u8) !void {
    prepareProcessor(trampoline, processor);
    const destinationAPIC: u8 = @intCast(processor.apicId);

    try lapic.sendINIT(destinationAPIC);
    try delayMs(10);
    try lapic.sendStartup(destinationAPIC, startupVector);
    try delayMs(1);

    if (!percpu.isOnline(processor)) {
        try lapic.sendStartup(destinationAPIC, startupVector);
    }

    // Wait approximately one second for the AP.
    for (0..100) |_| {
        if (percpu.isOnline(processor)) {
            return;
        }

        try delayMs(10);
    }

    if (!percpu.isOnline(processor)) {
        return error.ProcessorStartupTimeout;
    }
}

pub fn startAll(memory: *const boot.BootMemory) !void {
    if (!initialized) {
        return error.NotInitialized;
    }

    if (startupComplete) {
        return error.AlreadyStarted;
    }

    bootstrapPAT = msr.read(patRegister);
    const trampoline = try prepareTrampoline(memory);
    const startupVector: u8 = @intCast(memory.trampolineBase >> 12);

    for (percpu.processors()) |*processor| {
        if (processor.bootstrap) {
            continue;
        }

        try startProcessor(processor, trampoline, startupVector);
    }

    startupComplete = true;
}

fn apEntry(processor: *percpu.Processor) callconv(.c) noreturn {
    interrupts.disable();
    percpu.activate(processor, processor.kernelStackTop);
    interrupts.loadTable();

    // Ensure compatible MMIO cache attributes.
    if (msr.read(patRegister) != bootstrapPAT) {
        @panic("AP PAT configuration mismatch");
    }

    lapic.initializeLocal() catch @panic("AP Local APIC initialization failed");

    if (lapic.id() != processor.apicId) {
        @panic("APIC ID mismatch");
    }

    interrupts.enable();
    percpu.markOnline(processor);

    while (true) {
        asm volatile ("hlt");
    }
}
