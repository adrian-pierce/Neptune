const ioapic = @import("ioapic.zig");
const madt = @import("../ACPI/madt.zig");
const interrupts = @import("interrupts.zig");

pub const Route = struct {
    gsi: u32,
    vector: u8,

    pub fn setMasked(self: Route, masked: bool) !void {
        try ioapic.setMasked(self.gsi, masked);
    }
};

const ISAInterrupt = struct {
    gsi: u32,
    polarity: ioapic.Polarity = .activeHigh,
    trigger: ioapic.TriggerMode = .edge,
};

var isaRoutes: [16]?Route = @splat(null);

fn resolveISA(irqNumber: u8) !ISAInterrupt {
    if (irqNumber >= isaRoutes.len) {
        return error.InvalidISAInterrupt;
    }

    for (madt.overrides()) |override| {
        if (override.bus != 0 or override.source != irqNumber) {
            continue;
        }

        const polarity: ioapic.Polarity = switch (override.flags & 3) {
                0, 1 => .activeHigh,
                3 => .activeLow,
                else => return error.InvalidInterruptPolarity,
            };

        const trigger: ioapic.TriggerMode = switch ((override.flags >> 2) & 3) {
                0, 1 => .edge,
                3 => .level,
                else => return error.InvalidInterruptTrigger,
            };

        return .{
            .gsi = override.gsi,
            .polarity = polarity,
            .trigger = trigger,
        };
    }

    return .{
        .gsi = irqNumber,
    };
}

pub fn registerISA(irqNumber: u8, destinationAPIC: u8, handler: interrupts.Handler) !Route {
    const source = try resolveISA(irqNumber);

    if (isaRoutes[irqNumber] != null) {
        return error.IRQAlreadyRegistered;
    }

    for (isaRoutes) |existingRoute| {
        if (existingRoute) |route| {
            if (route.gsi == source.gsi) {
                return error.GSIAlreadyRegistered;
            }
        }
    }

    const vector = try interrupts.allocateVector(handler);
    errdefer interrupts.releaseUnpublishedVector(vector);
    try ioapic.configure(source.gsi, vector, destinationAPIC, source.polarity, source.trigger);

    const route = Route {
        .gsi = source.gsi,
        .vector = vector,
    };

    isaRoutes[irqNumber] = route;

    return route;
}
