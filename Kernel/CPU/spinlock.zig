pub const Spinlock = struct {
    state: u32 = 0,

    pub fn lock(self: *Spinlock) void {
        while (true) {
            if (@cmpxchgWeak(u32, &self.state, 0, 1, .acquire, .monotonic) == null) {
                return;
            }

            while (@atomicLoad(u32, &self.state, .monotonic) != 0) {
                asm volatile ("pause");
            }
        }
    }

    pub fn unlock(self: *Spinlock) void {
        @atomicStore(u32, &self.state, 0, .release);
    }
};
