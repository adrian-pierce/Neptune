const msr = @import("msr.zig");
const mmio = @import("../Memory/mmio.zig");

const apicBaseRegister: u32 = 0x1b;

const apicEnable: u64 = 1 << 11;
const x2apicEnable: u64 = 1 << 10;

const idRegister = 0x020;
const versionRegister = 0x030;
const taskPriorityRegister = 0x080;
const eoiRegister = 0x0b0;
const spuriousRegister = 0x0f0;

const timerRegister = 0x320;
const thermalRegister = 0x330;
const performanceRegister = 0x340;
const lint0Register = 0x350;
const lint1Register = 0x360;
const errorRegister = 0x370;
const timerInitialCount = 0x380;
const cmciRegister = 0x2f0;

const timerCurrentCount = 0x390;
const timerDivideRegister = 0x3e0;

const timerPeriodic: u32 = 1 << 17;
const divideBy16: u32 = 0x3;

const interruptMask: u32 = 1 << 16;
const softwareEnable: u32 = 1 << 8;

pub const spuriousVector: u8 = 0xff;

const interruptCommandLow = 0x300;
const interruptCommandHigh = 0x310;

const deliveryPending: u32 = 1 << 12;
const levelAssert: u32 = 1 << 14;

const deliveryINIT: u32 = 0b101 << 8;
const deliveryStartup: u32 = 0b110 << 8;

var registers: mmio.Region = undefined;
var initialized: bool = false;
var mappedPhysicalAddress: usize = 0;

pub fn init(physicalAddress: usize) !void {
    if (initialized) {
        return error.AlreadyInitialized;
    }

    registers = try mmio.mapPage(physicalAddress);
    mappedPhysicalAddress = physicalAddress;

    try initializeLocal();

    initialized = true;
}

pub fn initializeLocal() !void {
    var apicBase = msr.read(apicBaseRegister);

    if (apicBase & x2apicEnable != 0) {
        return error.X2APICUnsupported;
    }

    if (apicBase & 0x000f_ffff_ffff_f000 != mappedPhysicalAddress) {
        return error.APICAddressMismatch;
    }

    if (apicBase & apicEnable == 0) {
        apicBase |= apicEnable;
        msr.write(apicBaseRegister, apicBase);
    }

    const maximumLVT = (read(versionRegister) >> 16) & 0xff;

    write(timerRegister, interruptMask | 0x40);
    write(lint0Register, interruptMask | 0x41);
    write(lint1Register, interruptMask | 0x42);
    write(errorRegister, interruptMask | 0x43);

    if (maximumLVT >= 4) {
        write(performanceRegister, interruptMask | 0x44);
    }

    if (maximumLVT >= 5) {
        write(thermalRegister, interruptMask | 0x45);
    }

    if (maximumLVT >= 6) {
        write(cmciRegister, interruptMask | 0x46);
    }

    write(timerInitialCount, 0);
    write(taskPriorityRegister, 0);
    write(spuriousRegister, softwareEnable | spuriousVector);
}

fn waitForDelivery() !void {
    var remainingPolls: usize = 1_000_000;

    while (remainingPolls > 0) : (remainingPolls -= 1) {
        if (read(interruptCommandLow) & deliveryPending == 0) {
            return;
        }
        
        asm volatile ("pause");
    }

    return error.IPIDeliveryTimeout;
}

fn sendCommand(destinationAPIC: u8, command: u32) !void {
    try waitForDelivery();
    write(interruptCommandHigh, @as(u32, destinationAPIC) << 24);
    write(interruptCommandLow, command);
    try waitForDelivery();
}

pub fn sendINIT(destinationAPIC: u8) !void {
    try sendCommand(destinationAPIC, deliveryINIT | levelAssert);
}

pub fn sendStartup(destinationAPIC: u8, startupVector: u8) !void {
    try sendCommand(destinationAPIC, deliveryStartup | levelAssert | @as(u32, startupVector));
}

pub fn sendIPI(destinationAPIC: u8, vector: u8) !void {
    if (vector < 32 or vector == spuriousVector) {
        return error.InvalidInterruptVector;
    }

    try sendCommand(destinationAPIC, levelAssert | @as(u32, vector));
}

fn read(offset: usize) u32 {
    return registers.read32(offset);
}

fn write(offset: usize, value: u32) void {
    registers.write32(offset, value);
}

pub fn id() u8 {
    return @truncate(read(idRegister) >> 24);
}

pub fn version() u8 {
    return @truncate(read(versionRegister));
}

pub fn eoi() void {
    write(eoiRegister, 0);
}

pub fn startTimer(vector: u8, initialCount: u32) void {
    // Stop the previous timer.
    write(timerInitialCount, 0);
    write(timerDivideRegister, divideBy16);
    write(timerRegister, timerPeriodic | @as(u32, vector));
    write(timerInitialCount, initialCount);
}

pub fn stopTimer() void {
    write(timerRegister, read(timerRegister) | interruptMask);
    write(timerInitialCount, 0);
}

pub fn startCalibration() void {
    write(timerInitialCount, 0);
    write(timerDivideRegister, divideBy16);
    write(timerRegister, interruptMask | 0x40);
    write(timerInitialCount, 0xffff_ffff);
}

pub fn currentTimerCount() u32 {
    return read(timerCurrentCount);
}
