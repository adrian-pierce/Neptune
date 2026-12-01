pub const kernelCode: u16 = 0x08;
pub const kernelData: u16 = 0x10;
pub const userData: u16 = 0x1b;
pub const userCode: u16 = 0x23;
pub const tssSelector: u16 = 0x28;

const TSS = packed struct {
    reserved0: u32 = 0,

    rsp0: u64 = 0,
    rsp1: u64 = 0,
    rsp2: u64 = 0,

    reserved1: u64 = 0,

    ist1: u64 = 0,
    ist2: u64 = 0,
    ist3: u64 = 0,
    ist4: u64 = 0,
    ist5: u64 = 0,
    ist6: u64 = 0,
    ist7: u64 = 0,

    reserved2: u64 = 0,
    reserved3: u16 = 0,
    ioMapBase: u16 = 104,
};

var taskState: TSS align(16) = .{};
var doubleFaultStack: [16384]u8 align(16) = undefined;

const DescriptorPointer = packed struct(u80) {
    limit: u16,
    base: u64,
};

var descriptorTable: [7]u64 align(16) = .{
    0x0000000000000000,
    0x00af9a000000ffff,
    0x00cf92000000ffff,
    0x00cff2000000ffff,
    0x00affa000000ffff,
    0,
    0,
};

fn installTSSDescriptor() void {
    const baseAddress: u64 = @intFromPtr(&taskState);
    const limit: u64 = @bitSizeOf(TSS) / 8 - 1;

    descriptorTable[5] = (limit & 0xffff) | ((baseAddress & 0xffffff) << 16) | (@as(u64, 0x89) << 40) | (((limit >> 16) & 0xf) << 48) | (((baseAddress >> 24) & 0xff) << 56);
    descriptorTable[6] = baseAddress >> 32;
}

pub fn init(kernelStackTop: u64) void {
    setKernelStack(kernelStackTop);
    taskState.ist1 = @intFromPtr(&doubleFaultStack) + doubleFaultStack.len;
    installTSSDescriptor();

    const descriptorPointer = DescriptorPointer{
        .limit = @sizeOf(@TypeOf(descriptorTable)) - 1,
        .base = @intFromPtr(&descriptorTable),
    };

    asm volatile ("lgdt (%[pointer])"
        :
        : [pointer] "r" (&descriptorPointer),
        : .{ .memory = true });

    reloadSegments();
    asm volatile ("ltr %%ax"
        :
        : [selector] "{ax}" (tssSelector),
        : .{ .memory = true });
}

fn reloadSegments() void {
    asm volatile (
        \\ pushq $0x08
        \\ leaq 1f(%%rip), %%rax
        \\ pushq %%rax
        \\ lretq
        \\ 1:
        \\ movw $0x10, %%ax
        \\ movw %%ax, %%ds
        \\ movw %%ax, %%es
        \\ movw %%ax, %%ss
        \\ xorw %%ax, %%ax
        \\ movw %%ax, %%fs
        \\ movw %%ax, %%gs
        ::: .{ .rax = true, .memory = true });
}

pub fn setKernelStack(stackTop: u64) void {
    taskState.rsp0 = stackTop;
}
