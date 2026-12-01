pub const RemoteFlush = *const fn () void;
var remoteFlush: ?RemoteFlush = null;

pub fn readRoot() usize {
    return asm volatile ("mov %%cr3, %[root]"
        : [root] "=r" (-> usize),
    );
}

pub fn loadRoot(rootAddress: usize) void {
    asm volatile ("mov %[root], %%cr3"
        :
        : [root] "r" (rootAddress),
        : .{ .memory = true });
}

pub fn invalidatePage(virtualAddress: usize) void {
    asm volatile ("invlpg (%[address])"
        :
        : [address] "r" (virtualAddress),
        : .{ .memory = true });
}

pub fn flushLocal() void {
    loadRoot(readRoot());
}

pub fn configureShootdown(handler: RemoteFlush) void {
    remoteFlush = handler;
}

pub fn flushAll() void {
    flushLocal();

    if (remoteFlush) |flushRemote| {
        flushRemote();
    }
}
