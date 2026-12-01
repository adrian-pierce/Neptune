const Spinlock = @import("spinlock.zig").Spinlock;
const mmio = @import("../Memory/mmio.zig");
const madt = @import("../ACPI/madt.zig");

const registerSelect = 0x00;
const registerWindow = 0x10;

const idRegister = 0x00;
const versionRegister = 0x01;
const redirectionBase = 0x10;

const interruptMask: u32 = 1 << 16;
const activeLowBit: u32 = 1 << 13;
const levelTriggeredBit: u32 = 1 << 15;

var registerLock: Spinlock = .{};

pub const Polarity = enum {
    activeHigh,
    activeLow,
};

pub const TriggerMode = enum {
    edge,
    level,
};

pub const Controller = struct {
    registers: mmio.Region,
    gsiBase: u32,
    redirectionCount: u32,

    fn read(self: Controller, register: u32) u32 {
        self.registers.write32(registerSelect, register);

        return self.registers.read32(registerWindow);
    }

    fn write(self: Controller, register: u32, value: u32) void {
        self.registers.write32(registerSelect, register);
        self.registers.write32(registerWindow, value);
    }

    pub fn id(self: Controller) u8 {
        registerLock.lock();
        defer registerLock.unlock();
    
        return @truncate(self.read(idRegister) >> 24 & 0xf);
    }
    
    pub fn version(self: Controller) u8 {
        registerLock.lock();
        defer registerLock.unlock();
    
        return @truncate(self.read(versionRegister));
    }

    fn maskAll(self: Controller) void {
        for (0..self.redirectionCount) |index| {
            const register = redirectionBase + @as(u32, @intCast(index)) * 2;
            self.write(register, self.read(register) | interruptMask);
        }
    }
};

var controllerList: [16]Controller = undefined;
var controllerCount: usize = 0;
var initialized: bool = false;

pub fn init(descriptors: []const madt.IOAPIC) !void {
    if (initialized) {
        return error.AlreadyInitialized;
    }

    for (descriptors) |descriptor| {
        if (controllerCount >= controllerList.len) {
            return error.TooManyIOAPICs;
        }

        var controller = Controller{
            .registers = try mmio.mapPage(descriptor.physicalAddress),
            .gsiBase = descriptor.gsiBase,
            .redirectionCount = 0,
        };

        const versionValue = controller.read(versionRegister);
        controller.redirectionCount = ((versionValue >> 16) & 0xff) + 1;

        if (controller.redirectionCount > 120) {
            return error.InvalidRedirectionCount;
        }

        controller.maskAll();
        controllerList[controllerCount] = controller;
        controllerCount += 1;
    }

    initialized = true;
}

pub fn controllers() []const Controller {
    return controllerList[0..controllerCount];
}

const Redirection = struct {
    controller: Controller,
    register: u32,
};

fn findRedirection(gsi: u32) !Redirection {
    if (!initialized) {
        return error.NotInitialized;
    }

    for (controllers()) |controller| {
        if (gsi >= controller.gsiBase and gsi - controller.gsiBase < controller.redirectionCount) {
            const redirectionIndex = gsi - controller.gsiBase;

            return .{
                .controller = controller,
                .register = redirectionBase + redirectionIndex * 2,
            };
        }
    }

    return error.GSINotFound;
}

pub fn configure(gsi: u32, vector: u8, destinationAPIC: u8, polarity: Polarity, trigger: TriggerMode) !void {
    if (vector < 32 or vector == 255) {
        return error.InvalidInterruptVector;
    }

    const route = try findRedirection(gsi);

    registerLock.lock();
    defer registerLock.unlock();
    const controller = route.controller;
    const register = route.register;

    controller.write(register, controller.read(register) | interruptMask);
    controller.write(register + 1, @as(u32, destinationAPIC) << 24);
    var lowerEntry: u32 = @as(u32, vector) | interruptMask;

    if (polarity == .activeLow) {
        lowerEntry |= activeLowBit;
    }

    if (trigger == .level) {
        lowerEntry |= levelTriggeredBit;
    }

    controller.write(register, lowerEntry);
}

pub fn setMasked(gsi: u32, masked: bool) !void {
    const route = try findRedirection(gsi);

    registerLock.lock();
    defer registerLock.unlock();
    const controller = route.controller;
    var lowerEntry = controller.read(route.register);

    if (masked) {
        lowerEntry |= interruptMask;
    } else {
        lowerEntry &= ~interruptMask;
    }

    controller.write(route.register, lowerEntry);
}
