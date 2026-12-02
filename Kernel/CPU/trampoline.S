.section .rodata.ap_trampoline,"a",@progbits
.global apTrampoline
.hidden apTrampoline

apTrampoline:

.code16
    cli
    cld

    movw %cs, %ax
    movw %ax, %ds
    movw %ax, %es

    # EBX = trampoline physical base.
    movzwl %ax, %ebx
    shll $4, %ebx

    lgdtl 0x818

    # Enable protected mode.
    movl %cr0, %eax
    orl $1, %eax
    movl %eax, %cr0

    ljmpl *0x820

.org 0x100
.code32
    movw $0x10, %ax
    movw %ax, %ds
    movw %ax, %es
    movw %ax, %ss

    # Enable PAE and SSE.
    # Disable LA57 and PCID.
    movl %cr4, %eax
    andl $0xfffdefff, %eax
    orl $0x620, %eax
    movl %eax, %cr4

    # Load the physical PML4 address.
    movl 0x800(%ebx), %eax
    movl %eax, %cr3

    # Enable long mode and NX.
    movl $0xc0000080, %ecx
    rdmsr
    orl $0x900, %eax
    wrmsr

    # Enable paging and write protection.
    # Clear EM and TS.
    movl %cr0, %eax
    andl $0xfffffff3, %eax
    orl $0x80010003, %eax
    movl %eax, %cr0

    ljmpl *0x828(%ebx)

.org 0x200
.code64

    movw $0x10, %ax
    movw %ax, %ds
    movw %ax, %es
    movw %ax, %ss

    # Load the AP's private kernel stack.
    movq 0x808(%rbx), %rsp
    andq $-16, %rsp
    xorq %rbp, %rbp

    fninit
    ldmxcsr 0x830(%rbx)

    # First System V argument: Processor pointer.
    movq 0x810(%rbx), %rdi

    # Call the Zig AP entry point.
    movq 0x838(%rbx), %rax
    call *%rax

1:
    cli
    hlt
    jmp 1b

.org 0x800

    .quad 0             # CR3
    .quad 0             # Stack top
    .quad 0             # Processor pointer

    .word 31            # Temporary GDT limit
    .long 0             # Temporary GDT base
    .word 0             # Padding

    .long 0             # Protected-mode entry
    .word 0x08          # 32-bit code selector
    .word 0

    .long 0             # Long-mode entry
    .word 0x18          # 64-bit code selector
    .word 0

    .long 0x1f80        # Initial MXCSR
    .long 0
    .quad 0             # Zig entry point

.org 0x840

    .quad 0x0000000000000000
    .quad 0x00cf9a000000ffff
    .quad 0x00cf92000000ffff
    .quad 0x00af9a000000ffff

.org 4096

.section .note.GNU-stack,"",@progbits
