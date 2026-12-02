const std = @import("std");
const boot = @import("boot_info");
const CPU = @import("cpu.zig");
const UEFI = std.os.uefi;
const tables = UEFI.tables;
const pageSize = boot.pageSize;

var services: *tables.BootServices = undefined;
var systemTable: *tables.SystemTable = undefined;
var exitAttempted = false;

const LogLevel = enum { INFO, WARN, ERROR };

pub fn log(comptime level: LogLevel, comptime message: []const u8) void {
    if (exitAttempted) return;

    const console = systemTable.con_out orelse return;
    const line = "[Boot " ++ @tagName(level) ++ "]: " ++ message ++ "\r\n";
    _ = console.outputString(std.unicode.utf8ToUtf16LeStringLiteral(line)) catch false;
}

pub fn fail(comptime message: []const u8) noreturn {
    log(.ERROR, message);

    asm volatile ("cli" ::: .{ .memory = true });
    while (true) asm volatile ("hlt");
}

pub fn init(image: UEFI.Handle, table: *tables.SystemTable) void {
    systemTable = table;
    UEFI.handle = image;
    services = table.boot_services orelse fail("UEFI boot services unavailable");

    services.setWatchdogTimer(0, 0, null) catch fail("Could not disable watchdog");
}

pub fn allocatePool(size: usize) []align(8) u8 {
    return services.allocatePool(.loader_data, size) catch fail("Pool allocation failed");
}

pub fn freePool(buffer: []align(8) u8) void {
    services.freePool(buffer.ptr) catch {};
}

pub fn allocatePages(count: usize) u64 {
    if (count == 0 or count > std.math.maxInt(usize) / pageSize) fail("Invalid page count");

    const pages = services.allocatePages(.any, .loader_data, count) catch fail("Page allocation failed");
    @memset(std.mem.sliceAsBytes(pages), 0);

    return @intFromPtr(pages.ptr);
}

pub fn allocatePagesAt(address: u64, count: usize) ?u64 {
    const pages = services.allocatePages(.{ .address = @ptrFromInt(address) }, .loader_data, count) catch return null;
    @memset(std.mem.sliceAsBytes(pages), 0);
    return @intFromPtr(pages.ptr);
}

fn allocatePMMStorage(memory: *boot.BootMemory) void {
    const frameCount = memory.physicalLimit / pageSize;
    const bitmapSize = boot.bitmapStorageSize(frameCount);
    const storagePageCount = (bitmapSize + pageSize - 1) / pageSize;

    memory.pmmBitmapBase = allocatePages(storagePageCount);
    memory.pmmBitmapSize = storagePageCount * pageSize;
}

pub fn randomValue() u64 {
    const RNG = (services.locateProtocol(UEFI.protocol.Rng, null) catch null) orelse
        fail("KASLR requires the UEFI RNG protocol");

    var value: u64 = undefined;
    RNG.getRNG(null, std.mem.asBytes(&value)) catch fail("UEFI RNG failed");

    return value;
}

pub fn collectInfo(info: *boot.BootInfo) void {
    collectGraphics(info);
    if (info.framebufferAddress == 0) {
        log(.WARN, "No supported framebuffer found");
    }

    const Config = tables.ConfigurationTable;
    for (systemTable.configuration_table[0..systemTable.number_of_table_entries]) |table| {
        const GUID = table.vendor_guid;

        if (GUID.eql(Config.acpi_20_table_guid) or
            (info.rsdpAddress == 0 and GUID.eql(Config.acpi_10_table_guid)))
        {
            info.rsdpAddress = @intFromPtr(table.vendor_table);
        }

        if (GUID.eql(Config.smbios3_table_guid) or
            (info.smbiosAddress == 0 and GUID.eql(Config.smbios_table_guid)))
        {
            info.smbiosAddress = @intFromPtr(table.vendor_table);
        }
    }
}

fn collectGraphics(info: *boot.BootInfo) void {
    const Graphics = UEFI.protocol.GraphicsOutput;
    const graphics = (services.locateProtocol(Graphics, null) catch null) orelse return;

    const modeField: *const ?*Graphics.Mode = @ptrCast(&graphics.mode);
    const mode = modeField.* orelse return;

    const infoField: *const ?*Graphics.Mode.Info = @ptrCast(&mode.info);
    const modeInfo = infoField.* orelse return;

    const pixels = modeInfo.pixels_per_scan_line;
    const format = @backingInt(modeInfo.pixel_format);

    if (format >= 2 or pixels > std.math.maxInt(u32) / 4) return;

    info.framebufferAddress = mode.frame_buffer_base;
    info.framebufferSize = mode.frame_buffer_size;
    info.framebufferWidth = modeInfo.horizontal_resolution;
    info.framebufferHeight = modeInfo.vertical_resolution;
    info.framebufferPitch = pixels * 4;
    info.framebufferFormat = format;
}

const MemoryMap = struct {
    buffer: ?[]align(8) u8 = null,
    size: usize = 0,
    key: tables.MemoryMapKey = undefined,
    descriptorSize: usize = 0,
    version: u32 = 0,

    fn read(map: *MemoryMap) void {
        const spareDescriptors = 16;

        while (true) {
            const capacity = if (map.buffer) |buffer| buffer.len else 0;
            map.size = capacity;

            const status = services._getMemoryMap(
                &map.size,
                if (map.buffer) |buffer| buffer.ptr else null,
                &map.key,
                &map.descriptorSize,
                &map.version,
            );

            if (status != .buffer_too_small) {
                if (status != .success or map.descriptorSize < boot.MemoryDescriptor.minimumSize or
                    map.version != 1 or map.size == 0 or map.size > capacity or
                    map.size % map.descriptorSize != 0)
                    fail("Could not read the UEFI memory map");
                return;
            }

            if (map.descriptorSize < boot.MemoryDescriptor.minimumSize or
                map.descriptorSize > (std.math.maxInt(usize) - map.size) / spareDescriptors)
                fail("Invalid UEFI memory map size");

            if (map.buffer) |buffer| freePool(buffer);
            map.buffer = allocatePool(map.size + spareDescriptors * map.descriptorSize);
        }
    }
};

pub fn exit(info: *boot.BootInfo) void {
    var map: MemoryMap = .{};

    while (true) {
        map.read();
        info.memoryMapAddress = @intFromPtr(map.buffer.?.ptr);
        info.memoryMapSize = map.size;
        info.memoryMapDescriptorSize = map.descriptorSize;
        info.memoryMapDescriptorVersion = map.version;

        exitAttempted = true;
        services.exitBootServices(UEFI.handle, map.key) catch |err| {
            if (err == error.InvalidParameter) continue;
            fail("Could not exit UEFI boot services");
        };
        return;
    }
}

pub fn prepareMemory(memory: *boot.BootMemory) void {
    if (CPU.readCR4() & ((1 << 12) | (1 << 17)) != 0)
        fail("Five-level paging and PCID are unsupported");

    if (CPU.readCPUID(0x80000000).EAX < 0x80000001)
        fail("Extended CPU features unavailable");

    if (CPU.readCPUID(0x80000001).EDX & (1 << 20) == 0)
        fail("NX support is required");

    memory.trampolineBase = allocateTrampoline();
    memory.physicalLimit = findPhysicalLimit();
    allocatePMMStorage(memory);
    memory.root = buildPageTables(memory.physicalLimit);
}

fn findPhysicalLimit() u64 {
    const windowSize = 1 << 46;
    var limit: u64 = 0;

    var map: MemoryMap = .{};
    map.read();
    const buffer = map.buffer.?;
    defer freePool(buffer);

    var offset: usize = 0;
    while (offset < map.size) : (offset += map.descriptorSize) {
        const descriptor = boot.MemoryDescriptor.read(buffer[offset..][0..boot.MemoryDescriptor.minimumSize]);
        if (!descriptor.isRam() or descriptor.pageCount == 0) continue;
        if (descriptor.address > windowSize or descriptor.pageCount > (windowSize - descriptor.address) / pageSize)
            fail("Physical RAM exceeds the supported window");

        limit = @max(limit, descriptor.address + descriptor.pageCount * pageSize);
    }

    if (limit == 0) fail("No physical RAM found");

    return limit;
}

fn buildPageTables(limit: u64) u64 {
    const rootAddress = allocatePages(1);
    const root: *[512]u64 = @ptrFromInt(rootAddress);

    const addressMask = 0x000ffffffffff000;
    const hugePageSize = 2 * 1024 * 1024;
    const presentAndWritable = 0b11;
    const hugePage = 1 << 7;
    const noExecute = 1 << 63;

    var address: u64 = 0;
    while (address < limit) : (address += hugePageSize) {
        const rootIndex = address >> 39;

        if (root[rootIndex] == 0) {
            const table = allocatePages(1);
            root[rootIndex] = table | presentAndWritable;
            root[rootIndex + 256] = table | presentAndWritable | noExecute;
        }

        const directory: *[512]u64 = @ptrFromInt(root[rootIndex] & addressMask);
        const index = (address >> 30) & 511;
        if (directory[index] == 0) directory[index] = allocatePages(1) | presentAndWritable;

        const pages: *[512]u64 = @ptrFromInt(directory[index] & addressMask);
        pages[(address >> 21) & 511] = address | hugePage | presentAndWritable;
    }

    return rootAddress;
}

pub fn openBootVolume() *UEFI.protocol.File {
    const loaded = services.handleProtocol(UEFI.protocol.LoadedImage, UEFI.handle) catch null;
    const imageProtocol = loaded orelse fail("Loaded image protocol unavailable");
    const device = imageProtocol.device_handle orelse fail("Boot device unavailable");

    const filesystem = services.handleProtocol(UEFI.protocol.SimpleFileSystem, device) catch null;
    const fileSystem = filesystem orelse fail("Boot filesystem unavailable");

    return fileSystem.openVolume() catch fail("Could not open boot volume");
}

fn allocateTrampoline() u64 {
    var physicalAddress: u64 = 0x80000;
    while (physicalAddress >= 0x10000) : (physicalAddress -= pageSize) {
        if (allocatePagesAt(physicalAddress, 1)) |address| {
            return address;
        }
    }

    fail("Unable to allocate AP trampoline");
}
