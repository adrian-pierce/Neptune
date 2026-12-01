const std = @import("std");
const diagnostics = @import("../Runtime/diagnostics.zig");
const serial = @import("../Runtime/serial.zig");

fn hasErrorCode(comptime vector: u8) bool {
    return switch (vector) {
        8, 10, 11, 12, 13, 14, 17, 21, 29, 30 => true,
        else => false,
    };
}

const exceptionNames = [32][]const u8{
    "Division Error",
    "Debug",
    "Non-Maskable Interrupt",
    "Breakpoint",
    "Overflow",
    "Bound Range Exceeded",
    "Invalid Opcode",
    "Device Not Available",
    "Double Fault",
    "Reserved",
    "Invalid TSS",
    "Segment Not Present",
    "Stack Segment Fault",
    "General Protection Fault",
    "Page Fault",
    "Reserved",
    "x87 Floating Point Exception",
    "Alignment Check",
    "Machine Check",
    "SIMD Floating Point Exception",
    "Virtualization Exception",
    "Control Protection Exception",
    "Reserved",
    "Reserved",
    "Reserved",
    "Reserved",
    "Reserved",
    "Reserved",
    "Hypervisor Injection Exception",
    "VMM Communication Exception",
    "Security Exception",
    "Reserved",
};

pub fn install(setGate: fn (u8, u64, u3) void) void {
    inline for (0..32) |vector| {
        const Stub = ExceptionStub(vector);

        setGate(vector, @intFromPtr(&Stub.handler), if (vector == 8) 1 else 0);
    }
}

fn ExceptionStub(comptime vector: u8) type {
    return struct {
        fn handler() callconv(.naked) noreturn {
            asm volatile ((if (hasErrorCode(vector))
                    ""
                else
                    "pushq $0\n") ++
                    std.fmt.comptimePrint(
                        "pushq ${d}\n",
                        .{vector},
                    ) ++
                    \\ cli
                    \\ cld
                    \\ movq 0(%rsp), %rdi
                    \\ movq 8(%rsp), %rsi
                    \\ movq 16(%rsp), %rdx
                    \\ andq $-16, %rsp
                    \\ call exceptionDispatch
                    \\ 1:
                    \\ hlt
                    \\ jmp 1b
            );
        }
    };
}

fn readCR2() u64 {
    return asm volatile ("mov %%cr2, %[value]"
        : [value] "=r" (-> u64),
    );
}

export fn exceptionDispatch(vector: u64, errorCode: u64, instructionPointer: u64) callconv(.c) noreturn {
    diagnostics.beginPanic();
    serial.write("CPU exception: ");
    serial.write(exceptionNames[vector]);

    serial.write("\n[Neptune PANIC]: RIP: ");
    diagnostics.writeHex(instructionPointer);

    serial.write("\n[Neptune PANIC]: Error code = ");
    diagnostics.writeHex(errorCode);

    if (vector == 14) {
        serial.write("\n[Neptune PANIC]: CR2: ");
        diagnostics.writeHex(readCR2());
    }

    diagnostics.endPanic();
}
