// /init of the arm64 BOOT-ARM initramfs: prints a marker on the console (fd 1,
// which the kernel opens on /dev/console) and powers the machine off through
// reboot(LINUX_REBOOT_MAGIC1, LINUX_REBOOT_MAGIC2, LINUX_REBOOT_CMD_POWER_OFF).
// Built into a static ELF64 executable by initramfs-arm64.xsh.

        .text
        .global _start
_start:
        mov     x0, #1
        adr     x1, ready
        mov     x2, #(done - ready)
        mov     x8, #64                 // write
        svc     #0
        movz    x0, #0xdead
        movk    x0, #0xfee1, lsl #16
        movz    x1, #0x1969
        movk    x1, #0x2812, lsl #16
        movz    x2, #0xfedc
        movk    x2, #0x4321, lsl #16
        mov     x3, #0
        mov     x8, #142                // reboot
        svc     #0
        mov     x0, #0
        mov     x8, #94                 // exit_group
        svc     #0
1:      b       1b
ready:  .ascii  "xvmm init\n"
done:
