all:
	@clear
	@mkdir -p _BUILD/EFI/BOOT
	@zig build-exe -O ReleaseFast -mcpu baseline -fllvm -mno-red-zone -fno-stack-check -fno-stack-protector -target x86_64-uefi -fentry=EfiMain \
		--dep boot_info -Mroot=Bootloader/main.zig -Mboot_info=Shared/BootInfo.zig \
		-femit-bin=_BUILD/EFI/BOOT/BOOTX64.EFI

	@zig build-obj -O ReleaseFast -mcpu baseline -fllvm -mno-red-zone -fno-stack-check -fno-stack-protector -target x86_64-freestanding -fPIC \
		--dep boot_info -Mroot=Kernel/main.zig -Mboot_info=Shared/BootInfo.zig \
		-femit-bin=_BUILD/neptune-kernel.o

	@@zig cc -target x86_64-freestanding-none -c Kernel/CPU/trampoline.S -o _BUILD/ap-trampoline.o
	@ld.lld -pie --no-dynamic-linker -z separate-loadable-segments -e kernelMain \
		_BUILD/neptune-kernel.o _BUILD/ap-trampoline.o -o _BUILD/neptune-Lovelace

	@install -m 644 /usr/share/edk2/x64/OVMF_VARS.4m.fd _BUILD/OVMF_VARS.fd
	@qemu-system-x86_64 -display none -serial stdio -monitor none -no-reboot -smp 4 -m 2G -net none -device virtio-rng-pci \
		-drive if=pflash,format=raw,unit=0,readonly=on,file=/usr/share/edk2/x64/OVMF_CODE.4m.fd \
		-drive if=pflash,format=raw,unit=1,file=_BUILD/OVMF_VARS.fd \
		-drive if=none,id=neptune,format=raw,readonly=on,file=fat:_BUILD \
		-device virtio-blk-pci,drive=neptune

clean:
	@clear
	@rm -rf _BUILD
