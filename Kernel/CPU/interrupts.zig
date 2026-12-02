const std = @import("std");
const gdt = @import("gdt.zig");
const exceptions = @import("exceptions.zig");
const lapic = @import("lapic.zig");

pub const Handler = *const fn () void;

var handlers: [256]?Handler = @splat(null);

pub fn register(vector: u8, handler: Handler) !void {
    if (vector < 32 or vector == lapic.spuriousVector) {
        return error.InvalidInterruptVector;
    }

    if (handlers[vector] != null) {
        return error.HandlerAlreadyRegistered;
    }

    handlers[vector] = handler;
}

pub fn allocateVector(handler: Handler) !u8 {
    for (0x50..0xe0) |vectorIndex| {
        if (handlers[vectorIndex] == null) {
            const vector: u8 = @intCast(vectorIndex);
            try register(vector, handler);

            return vector;
        }
    }

    return error.NoFreeInterruptVectors;
}

pub fn releaseUnpublishedVector(vector: u8) void {
    if (vector < 0x50 or vector >= 0xe0) {
        @panic("Invalid external interrupt vector");
    }

    handlers[vector] = null;
}

export fn interruptDispatch(vector: u64) callconv(.c) void {
    if (handlers[vector]) |handler| {
        handler();
    }

    lapic.eoi();
}

fn InterruptStub(comptime vector: u8) type {
    return struct {
        fn handler() callconv(.naked) noreturn {
            asm volatile (
                \\ pushq %rax
                \\ pushq %rbx
                \\ pushq %rcx
                \\ pushq %rdx
                \\ pushq %rsi
                \\ pushq %rdi
                \\ pushq %rbp
                \\ pushq %r8
                \\ pushq %r9
                \\ pushq %r10
                \\ pushq %r11
                \\ pushq %r12
                \\ pushq %r13
                \\ pushq %r14
                \\ pushq %r15
                \\ cld
                \\ movq %rsp, %rbx
                \\ andq $-16, %rsp
                \\ subq $512, %rsp
                \\ fxsave64 (%rsp)
            ++ "\n" ++ std.fmt.comptimePrint("movq ${d}, %rdi\n", .{vector}) ++
                \\ call interruptDispatch
                \\ fxrstor64 (%rsp)
                \\ movq %rbx, %rsp
                \\ popq %r15
                \\ popq %r14
                \\ popq %r13
                \\ popq %r12
                \\ popq %r11
                \\ popq %r10
                \\ popq %r9
                \\ popq %r8
                \\ popq %rbp
                \\ popq %rdi
                \\ popq %rsi
                \\ popq %rdx
                \\ popq %rcx
                \\ popq %rbx
                \\ popq %rax
                \\ iretq
            );
        }
    };
}

pub fn init() void {
    exceptions.install(setGate);

    inline for (32..lapic.spuriousVector) |vector| {
        const Stub = InterruptStub(vector);
        setGate(vector, @intFromPtr(&Stub.handler), 0);
    }

    setGate(lapic.spuriousVector, @intFromPtr(&spuriousHandler), 0);
    loadTable();
}

fn spuriousHandler() callconv(.naked) noreturn {
    asm volatile ("iretq");
}

pub fn enable() void {
    asm volatile ("sti" ::: .{ .memory = true });
}

pub fn disable() void {
    asm volatile ("cli" ::: .{ .memory = true });
}

const InterruptGate = extern struct {
    offsetLow: u16,
    selector: u16,
    ist: u8,
    attributes: u8,
    offsetMiddle: u16,
    offsetHigh: u32,
    reserved: u32,
};

const DescriptorPointer = packed struct(u80) {
    limit: u16,
    base: u64,
};

var interruptTable: [256]InterruptGate align(16) = @splat(std.mem.zeroes(InterruptGate));

fn setGate(vector: u8, handlerAddress: u64, istIndex: u3) void {
    interruptTable[vector] = .{
        .offsetLow = @truncate(handlerAddress),
        .selector = gdt.kernelCode,
        .ist = istIndex,
        .attributes = 0x8e,
        .offsetMiddle = @truncate(handlerAddress >> 16),
        .offsetHigh = @truncate(handlerAddress >> 32),
        .reserved = 0,
    };
}

pub fn loadTable() void {
    const descriptorPointer = DescriptorPointer{
        .limit = @sizeOf(@TypeOf(interruptTable)) - 1,
        .base = @intFromPtr(&interruptTable),
    };

    asm volatile ("lidt (%[pointer])"
        :
        : [pointer] "r" (&descriptorPointer),
        : .{ .memory = true });
}

comptime {
    if (@sizeOf(InterruptGate) != 16) {
        @compileError("Invalid IDT entry size");
    }
}
