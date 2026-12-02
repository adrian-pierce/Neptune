const gdt = @import("gdt.zig");
const msr = @import("msr.zig");

const gsBaseRegister: u32 = 0xc0000101;
pub const maximumProcessors: usize = 256;

pub const Processor = struct {
    index: usize = 0,
    apicId: u32 = 0,
    bootstrap: bool = false,
    online: u32 = 0,
    kernelStackTop: usize = 0,
    tlbAcknowledgment: u64 = 0,
    descriptors: gdt.DescriptorState = .{},
};

var processorList: [maximumProcessors]Processor = @splat(.{});
var processorCount: usize = 0;

pub fn register(apicId: u32, bootstrap: bool) !*Processor {
    if (processorCount >= processorList.len) {
        return error.TooManyProcessors;
    }

    for (processors()) |processor| {
        if (processor.apicId == apicId) {
            return error.DuplicateAPICId;
        }
    }

    const processor = &processorList[processorCount];
    processor.index = processorCount;
    processor.apicId = apicId;
    processor.bootstrap = bootstrap;
    processorCount += 1;

    return processor;
}

pub fn activate(processor: *Processor, kernelStackTop: usize) void {
    processor.kernelStackTop = kernelStackTop;

    gdt.init(&processor.descriptors, kernelStackTop);
    msr.write(gsBaseRegister, @intFromPtr(processor));
}

pub fn current() *Processor {
    const processorAddress = msr.read(gsBaseRegister);

    if (processorAddress == 0) {
        @panic("CPU-local state not initialized");
    }

    return @ptrFromInt(processorAddress);
}

pub fn markOnline(processor: *Processor) void {
    @atomicStore(u32, &processor.online, 1, .release);
}

pub fn isOnline(processor: *const Processor) bool {
    return @atomicLoad(u32, &processor.online, .acquire) != 0;
}

pub fn processors() []Processor {
    return processorList[0..processorCount];
}

pub fn onlineCount() usize {
    var count: usize = 0;
    for (processors()) |*processor| {
        if (isOnline(processor)) {
            count += 1;
        }
    }

    return count;
}
