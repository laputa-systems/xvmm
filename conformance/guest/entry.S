/* Entry points of the probe guest: PVH, the 64-bit Linux boot protocol, the
   application-processor trampoline and the interrupt stubs. */
.set CR0_PE_ET_PG, 0x80000011
.set STACK, 0x4000

.section .note.pvh, "a", @note
.align 4
.long 4, 4, 18
.asciz "Xen"
.long pvh_start

.section .text
.code32
.globl pvh_start
pvh_start:
    cli
    mov %ebx, %ebp
    mov $1, %edx
    jmp long_mode

long_mode:
    mov $page_root, %eax
    mov %eax, %cr3
    mov %cr4, %eax
    or $0x620, %eax
    mov %eax, %cr4
    mov $0xc0000080, %ecx
    mov %edx, %esi
    rdmsr
    or $0x100, %eax
    wrmsr
    mov %esi, %edx
    mov $CR0_PE_ET_PG, %eax
    mov %eax, %cr0
    lgdt gdt_pointer
    ljmp $8, $boot64

.code64
.globl linux_start
linux_start:
    cli
    cld
    mov %rsi, %rbp
    mov $2, %edx
    mov $page_root, %rax
    mov %rax, %cr3
    mov %cr4, %rax
    or $0x620, %rax
    mov %rax, %cr4
    lgdt gdt_pointer
    pushq $8
    lea boot64(%rip), %rax
    push %rax
    lretq

boot64:
    mov $16, %eax
    mov %eax, %ds
    mov %eax, %es
    mov %eax, %ss
    xor %eax, %eax
    mov %eax, %fs
    mov %eax, %gs
    mov $stacks + STACK, %rsp
    mov %edx, %edi
    mov %ebp, %esi
    call probe_main
1:  cli
    hlt
    jmp 1b

/* Copied to 0x8000 for each application processor. */
.globl trampoline, trampoline_end, trampoline_id
.code16
trampoline:
    cli
    xor %ax, %ax
    mov %ax, %ds
    lgdtl 0x8000 + (trampoline_gdt - trampoline)
    mov $page_root, %eax
    mov %eax, %cr3
    mov $0x620, %eax
    mov %eax, %cr4
    mov $0xc0000080, %ecx
    mov $0x100, %eax
    xor %edx, %edx
    wrmsr
    mov $CR0_PE_ET_PG, %eax
    mov %eax, %cr0
    ljmpl $8, $processor64
.align 8
trampoline_gdt:
    .word 23
    .long gdt
trampoline_end:

.code64
processor64:
    mov $16, %eax
    mov %eax, %ds
    mov %eax, %es
    mov %eax, %ss
    mov processor_id, %edi
    mov %edi, %eax
    inc %eax
    imul $STACK, %eax, %eax
    lea stacks(%rax), %rsp
    call processor_main
1:  cli
    hlt
    jmp 1b

/* Every vector pushes an error code and its number. */
.globl stubs
.align 16
stubs:
.set vector, 0
.rept 256
    .align 16
    .if vector == 8 || (vector >= 10 && vector <= 14) || vector == 17 || vector == 21 || vector == 29 || vector == 30
    .else
    pushq $0
    .endif
    pushq $vector
    jmp interrupt
    .set vector, vector + 1
.endr

interrupt:
    push %rax
    push %rcx
    push %rdx
    push %rsi
    push %rdi
    push %r8
    push %r9
    push %r10
    push %r11
    cld
    mov 72(%rsp), %rdi
    mov 80(%rsp), %rsi
    lea 88(%rsp), %rdx
    call interrupt_main
    pop %r11
    pop %r10
    pop %r9
    pop %r8
    pop %rdi
    pop %rsi
    pop %rdx
    pop %rcx
    pop %rax
    add $16, %rsp
    iretq

/* int mark(u64 *context): like setjmp. void resume(u64 *context). */
.globl mark, resume
mark:
    mov %rbx, (%rdi)
    mov %rbp, 8(%rdi)
    mov %r12, 16(%rdi)
    mov %r13, 24(%rdi)
    mov %r14, 32(%rdi)
    mov %r15, 40(%rdi)
    lea 8(%rsp), %rax
    mov %rax, 48(%rdi)
    mov (%rsp), %rax
    mov %rax, 56(%rdi)
    xor %eax, %eax
    ret
resume:
    mov (%rdi), %rbx
    mov 8(%rdi), %rbp
    mov 16(%rdi), %r12
    mov 24(%rdi), %r13
    mov 32(%rdi), %r14
    mov 40(%rdi), %r15
    mov 48(%rdi), %rsp
    mov $1, %eax
    jmp *56(%rdi)

.section .data
.align 16
.globl gdt
gdt:
    .quad 0
    .quad 0x00af9b000000ffff
    .quad 0x00cf93000000ffff
gdt_pointer:
    .word 23
    .quad gdt
.globl processor_id
processor_id:
    .long 0

/* Identity mapping of the first 512 GiB in 1 GiB pages. */
.align 4096
page_root:
    .quad page_directory + 3
    .fill 511, 8, 0
page_directory:
.set gigabyte, 0
.rept 512
    .quad (gigabyte << 30) | 0x83
    .set gigabyte, gigabyte + 1
.endr

.section .bss
.align 16
.globl stacks
stacks:
    .space STACK * 9
