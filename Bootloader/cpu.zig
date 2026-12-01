const boot = @import("boot_info");

pub fn EFIEntry() callconv(.naked) noreturn {
    asm volatile (
        \\ cld
        \\ mov %cr0, %rax
        \\ and $-13, %rax
        \\ or $2, %rax
        \\ mov %rax, %cr0
        \\ mov %cr4, %rax
        \\ or $0x600, %rax
        \\ mov %rax, %cr4
        \\ fninit
        \\ sub $8, %rsp
        \\ movl $0x1f80, (%rsp)
        \\ ldmxcsr (%rsp)
        \\ add $8, %rsp
        \\ jmp bootMain
    );
}

pub fn readCR4() u64 {
    return asm volatile ("mov %%cr4, %[value]"
        : [value] "=r" (-> u64),
    );
}

const CPUIDResult = struct { EAX: u32, EDX: u32 };

pub fn readCPUID(leaf: u32) CPUIDResult {
    var EAX: u32 = undefined;
    var ECX: u32 = undefined;
    var EDX: u32 = undefined;

    asm volatile ("cpuid"
        : [EAX] "={eax}" (EAX),
          [EDX] "={edx}" (EDX),
          [ECX] "={ecx}" (ECX),
        : [leaf] "{eax}" (leaf),
          [subleaf] "{ecx}" (@as(u32, 0)),
        : .{ .ebx = true });

    return .{ .EAX = EAX, .EDX = EDX };
}

pub extern fn neptuneEnterKernel(
    entry: u64,
    info: *boot.BootInfo,
    stackTop: u64,
    memory: *boot.BootMemory,
) callconv(.c) noreturn;

fn enterKernelTrampoline() callconv(.naked) noreturn {
    asm volatile (
        \\ cli
        \\ cld
        \\ mov %rcx, %r10
        \\ mov %rdx, %rdi
        \\ mov %r9, %rsi
        \\ mov %r8, %rsp
        \\ and $-16, %rsp
        \\ xor %rbp, %rbp
        \\ mov $0xc0000080, %ecx
        \\ rdmsr
        \\ or $0x800, %eax
        \\ wrmsr
        \\ mov %cr4, %rax
        \\ and $-129, %rax
        \\ mov %rax, %cr4
        \\ mov 24(%rsi), %rax
        \\ mov %rax, %cr3
        \\ call *%r10
        \\ 1:
        \\ hlt
        \\ jmp 1b
    );
}

comptime {
    @export(&enterKernelTrampoline, .{ .name = "neptuneEnterKernel" });
}
