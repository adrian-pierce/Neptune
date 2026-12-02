const percpu = @import("perCPU.zig");
const lapic = @import("lapic.zig");
const interrupts = @import("interrupts.zig");
const Spinlock = @import("spinlock.zig").Spinlock;

pub const shootdownVector: u8 = 0xe0;

var shootdownLock: Spinlock = .{};
var shootdownGeneration: u64 = 0;
var initialized: bool = false;

pub fn generation() u64 {
    return @atomicLoad(u64, &shootdownGeneration, .acquire);
}

pub fn init() !void {
    if (initialized) {
        return error.AlreadyInitialized;
    }

    try interrupts.register(shootdownVector, handleShootdown);
    initialized = true;
}

pub fn readRoot() usize {
    return asm volatile ("mov %%cr3, %[root]"
        : [root] "=r" (-> usize),
    );
}

pub fn loadRoot(rootAddress: usize) void {
    asm volatile ("mov %[root], %%cr3"
        :
        : [root] "r" (rootAddress),
        : .{ .memory = true }
    );
}

pub fn invalidatePage(virtualAddress: usize) void {
    asm volatile ("invlpg (%[address])"
        :
        : [address] "r" (virtualAddress),
        : .{ .memory = true }
    );
}

pub fn flushLocal() void {
    loadRoot(readRoot());
}

fn handleShootdown() void {
    const generations = @atomicLoad(u64, &shootdownGeneration, .acquire);
    flushLocal();

    const processor = percpu.current();
    @atomicStore(u64, &processor.tlbAcknowledgment, generations, .release);
}

pub fn flushAll() void {
    if (!initialized) {
        flushLocal();
        return;
    }

    shootdownLock.lock();
    defer shootdownLock.unlock();
    const currentProcessor = percpu.current();
    const generations = @atomicRmw(u64, &shootdownGeneration, .Add, 1, .acq_rel) +% 1;

    flushLocal();
    @atomicStore(u64, &currentProcessor.tlbAcknowledgment, generations, .release);

    for (percpu.processors()) |*processor| {
        if (processor == currentProcessor or !percpu.isOnline(processor)) {
            continue;
        }

        lapic.sendIPI(@intCast(processor.apicId), shootdownVector) catch @panic("TLB shootdown IPI failed");
    }

    // Wait until every targeted CPU acknowledges.
    for (percpu.processors()) |*processor| {
        if (processor == currentProcessor or !percpu.isOnline(processor)) {
            continue;
        }

        var remainingPolls: usize = 100_000_000;
        while (@atomicLoad(u64, &processor.tlbAcknowledgment, .acquire) != generations) {
            if (remainingPolls == 0) {
                @panic("TLB shootdown timeout");
            }

            remainingPolls -= 1;
            asm volatile ("pause");
        }
    }
}
