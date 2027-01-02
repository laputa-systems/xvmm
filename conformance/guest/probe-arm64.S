// The AArch64 probe guest: runs a list of operations and reports each result on
// a serial port, like guest/probe.c on x86. The image is a flat arm64 Linux
// Image: a 64-byte header (ARM\x64 magic at 0x38) then code, loaded at the
// board's kernel load address with the script block at image offset 0x8000
// (struct script, same layout as probe.c). The evaluator patches the operations
// into .script and the serial port into the script's reserved word at offset 24:
// low 32 bits its base address, bit 32 set for a PL011 and clear for an
// ns16550a (the board's serial, as Firecracker's arm64 board has it).
//
// Shutdown: PSCI SYSTEM_OFF through HVC. AArch64-specific operations start at
// code 64; see lib/arm.xsh.

        .text
        .balign 4096
        .global _start
_image:
        b       1f                      // code0: branch over the header
        .word   0                       // code1
        .quad   0                       // text_offset
        .quad   0                       // image_size: build fills the real size
        .quad   10                      // flags: little-endian (0), 4 KiB pages (1), placement anywhere (1)
        .quad   0, 0, 0                 // res2, res3, res4
        .word   0x644d5241              // magic "ARMd"
        .word   0                       // res5
1:
_start:
        adr     x19, script             // x19 = script block
        mov     sp, x19                 // stack grows down from the script
        adr     x1, fdt_ptr             // the monitor passes the device tree in x0
        str     x0, [x1]
        adr     x0, vectors             // EL1 IRQ vectors
        msr     vbar_el1, x0
        isb
        bl      gic_enable              // bring up the GIC so device interrupts are delivered
        ldr     x13, [x19, #24]         // serial: base in the low 32 bits, bit 32 PL011
        lsr     x14, x13, #32
        mov     w13, w13
        ldr     x18, [x19, #16]         // count
        add     x20, x19, #32           // op pointer
        add     x21, x20, x18, lsl #5   // end of the operations
        adr     x0, m_probe
        bl      puts
        b       loop

        .balign 16
        .ltorg

// ---------------------------------------------------------------- output

// putc: w0 = byte, to the serial port in x13; x14 selects PL011 (nonzero) or
// ns16550a (zero).
putc:
        cbnz    x14, 2f
1:      ldrb    w10, [x13, #5]          // 16550 line status: THRE (bit 5)
        tbz     w10, #5, 1b             // wait while the transmitter holds a byte
        strb    w0, [x13]
        ret
2:      ldr     w10, [x13, #0x18]       // PL011 flag register: TXFF (bit 5)
        tbnz    w10, #5, 2b
        str     w0, [x13]
        ret

// puts: x0 = NUL-terminated string
puts:
        stp     x29, x30, [sp, #-16]!
        mov     x29, sp
        mov     x7, x0
2:      ldrb    w0, [x7], #1
        cbz     w0, 3f
        bl      putc
        b       2b
3:      ldp     x29, x30, [sp], #16
        ret

// put_hex: x0 = value, w1 = digits
put_hex:
        stp     x29, x30, [sp, #-32]!
        mov     x29, sp
        str     x0, [sp, #16]
        mov     w6, w1
4:      subs    w6, w6, #1
        b.mi    5f
        lsl     w4, w6, #2
        ldr     x5, [sp, #16]
        lsr     x5, x5, x4
        and     w5, w5, #15
        adr     x11, hexdigits
        ldrb    w0, [x11, x5]
        bl      putc
        b       4b
5:      ldp     x29, x30, [sp], #32
        ret

// put_num: x0 = value, at least one hex digit
put_num:
        clz     x1, x0
        mov     w2, #64
        sub     w2, w2, w1
        add     w2, w2, #3
        lsr     w2, w2, #2
        mov     w3, #1
        cmp     w2, w3
        csel    w1, w2, w3, gt
        b       put_hex

// label: w0 = tag, prints "TAG="
label:
        stp     x29, x30, [sp, #-32]!
        mov     x29, sp
        str     x0, [sp, #16]
        bl      put_num
        mov     w0, #0x3d
        bl      putc
        ldr     x0, [sp, #16]
        ldp     x29, x30, [sp], #32
        ret

// value: x0 = tag, x1 = value, prints "TAG=VALUE\n"
value:
        stp     x29, x30, [sp, #-32]!
        mov     x29, sp
        stp     x0, x1, [sp, #16]
        bl      label
        ldr     x0, [sp, #24]
        bl      put_num
        mov     w0, #10
        bl      putc
        ldp     x29, x30, [sp], #32
        ret

// report: x0 = tag, x1 = string, prints "TAG=STRING\n"
report:
        stp     x29, x30, [sp, #-32]!
        mov     x29, sp
        stp     x0, x1, [sp, #16]
        bl      label
        ldr     x0, [sp, #24]
        bl      puts
        mov     w0, #10
        bl      putc
        ldp     x29, x30, [sp], #32
        ret

// newline
newline:
        mov     w0, #10
        b       putc

// ---------------------------------------------------------------- memory

// load: x0 = address, w1 = width in bytes -> x0. Misaligned addresses
// assemble the bytes, so a case never depends on host alignment policy.
load:
        cmp     w1, #1
        b.ne    1f
        ldrb    w0, [x0]
        ret
1:      cmp     w1, #2
        b.ne    2f
        tst     x0, #1
        b.eq    11f
        ldrb    w2, [x0]
        ldrb    w3, [x0, #1]
        orr     w0, w2, w3, lsl #8
        ret
11:     ldrh    w0, [x0]
        ret
2:      cmp     w1, #4
        b.ne    3f
        tst     x0, #3
        b.eq    21f
        ldrb    w2, [x0]
        ldrb    w3, [x0, #1]
        orr     w2, w2, w3, lsl #8
        ldrb    w3, [x0, #2]
        orr     w2, w2, w3, lsl #16
        ldrb    w3, [x0, #3]
        orr     w0, w2, w3, lsl #24
        ret
21:     ldr     w0, [x0]
        ret
3:      tst     x0, #7
        b.eq    31f
        ldrb    w1, [x0]
        ldrb    w2, [x0, #1]
        orr     w1, w1, w2, lsl #8
        ldrb    w2, [x0, #2]
        orr     x1, x1, x2, lsl #16
        ldrb    w2, [x0, #3]
        orr     x1, x1, x2, lsl #24
        ldrb    w2, [x0, #4]
        orr     x1, x1, x2, lsl #32
        ldrb    w2, [x0, #5]
        orr     x1, x1, x2, lsl #40
        ldrb    w2, [x0, #6]
        orr     x1, x1, x2, lsl #48
        ldrb    w2, [x0, #7]
        orr     x0, x1, x2, lsl #56
        ret
31:     ldr     x0, [x0]
        ret

// store: x0 = address, x1 = value, w2 = width. Misaligned addresses store
// byte by byte for the same reason.
store:
        cmp     w2, #1
        b.ne    1f
        strb    w1, [x0]
        ret
1:      cmp     w2, #2
        b.ne    2f
        tst     x0, #1
        b.eq    11f
        strb    w1, [x0]
        lsr     w3, w1, #8
        strb    w3, [x0, #1]
        ret
11:     strh    w1, [x0]
        ret
2:      cmp     w2, #4
        b.ne    3f
        tst     x0, #3
        b.eq    21f
        strb    w1, [x0]
        lsr     w3, w1, #8
        strb    w3, [x0, #1]
        lsr     w3, w1, #16
        strb    w3, [x0, #2]
        lsr     w3, w1, #24
        strb    w3, [x0, #3]
        ret
21:     str     w1, [x0]
        ret
3:      tst     x0, #7
        b.eq    31f
        strb    w1, [x0]
        lsr     x2, x1, #8
        strb    w2, [x0, #1]
        lsr     x2, x1, #16
        strb    w2, [x0, #2]
        lsr     x2, x1, #24
        strb    w2, [x0, #3]
        lsr     x2, x1, #32
        strb    w2, [x0, #4]
        lsr     x2, x1, #40
        strb    w2, [x0, #5]
        lsr     x2, x1, #48
        strb    w2, [x0, #6]
        lsr     x2, x1, #56
        strb    w2, [x0, #7]
        ret
31:     str     x1, [x0]
        ret

// sum: x0 = address, x1 = length -> x0 FNV-1a 64-bit hash of the bytes
sum:
        // FNV-1a 64-bit: seed 0xcbf29ce484222325, multiplier 0x100000001b3
        movz    x2, #0x2325
        movk    x2, #0x8422, lsl #16
        movk    x2, #0x9ce4, lsl #32
        movk    x2, #0xcbf2, lsl #48
        mov     x3, x0
        add     x4, x0, x1
        movz    x6, #0x01b3
        movz    x7, #0x0001, lsl #48
        lsr     x7, x7, #8
        orr     x6, x6, x7
1:      cmp     x3, x4
        b.hs    2f
        ldrb    w5, [x3], #1
        eor     x2, x2, x5
        mul     x2, x2, x6
        b       1b
2:      mov     x0, x2
        ret

// pattern: x0 = seed, x1 = address -> x0 (same formula as probe.c)
pattern:
        // (address ^ seed) * 0x9e3779b97f4a7c15, then v ^ (v >> 29)
        eor     x2, x0, x1
        movz    x3, #0x7c15
        movk    x3, #0x9e37, lsl #16
        movk    x3, #0x79b9, lsl #32
        movk    x3, #0x9e37, lsl #48
        mul     x2, x2, x3
        lsr     x3, x2, #29
        eor     x0, x2, x3
        ret

// ---------------------------------------------------------------- main loop

loop:
        cmp     x20, x21
        b.hs    done
        ldrh    w0, [x20]               // code
        ldrh    w23, [x20, #2]          // width
        ldr     w22, [x20, #4]          // tag
        ldr     x24, [x20, #8]          // a
        ldr     x25, [x20, #16]         // b
        ldr     x26, [x20, #24]         // c
        add     x20, x20, #32           // next op

        cmp     w0, #1
        b.eq    op_print
        cmp     w0, #2
        b.eq    op_read
        cmp     w0, #3
        b.eq    op_write
        cmp     w0, #6
        b.eq    op_dump
        cmp     w0, #7
        b.eq    op_copy
        cmp     w0, #8
        b.eq    op_fill
        cmp     w0, #16
        b.eq    op_sleep
        cmp     w0, #19
        b.eq    op_halt
        cmp     w0, #21
        b.eq    op_sum
        cmp     w0, #22
        b.eq    op_check_zero
        cmp     w0, #26
        b.eq    op_info
        cmp     w0, #27
        b.eq    op_repeat
        cmp     w0, #29
        b.eq    op_order
        cmp     w0, #30
        b.eq    op_match
        cmp     w0, #31
        b.eq    op_add
        cmp     w0, #32
        b.eq    op_processor
        cmp     w0, #33
        b.eq    op_pattern
        cmp     w0, #34
        b.eq    op_check_pattern
        cmp     w0, #64
        b.eq    op_psci
        cmp     w0, #65
        b.eq    op_sysread
        cmp     w0, #66
        b.eq    op_syswrite
        cmp     w0, #67
        b.eq    op_uart_read
        cmp     w0, #68
        b.eq    op_counter
        cmp     w0, #24
        b.eq    op_start_cpu
        cmp     w0, #11
        b.eq    op_irq_count
        cmp     w0, #12
        b.eq    op_irq_wait
        cmp     w0, #23
        b.eq    op_timer
        cmp     w0, #35
        b.eq    op_irq_clear
        cmp     w0, #9
        b.eq    op_wait_memory
        cmp     w0, #36
        b.eq    op_wait_change
        cmp     w0, #38
        b.eq    op_wait_same
        cmp     w0, #40
        b.eq    op_move
        cmp     w0, #41
        b.eq    op_wait_reach
        cmp     w0, #25
        b.eq    op_run_cpu
        mov     x1, x22
        // unknown
        adr     x2, m_unknown
        b       op_report

op_print:
        movz    x4, #0x0001, lsl #16
        add     x0, x19, x4
        add     x0, x0, #32
        add     x0, x0, x24
        mov     x1, x25
        bl      putn
        bl      newline
        b       loop

op_read:
        mov     x0, x24
        mov     w1, w23
        bl      load
        mov     x27, x0
        mov     x0, x22
        bl      label
        mov     x0, x27
        add     w1, w23, w23            // 2 * width digits, as probe.c
        bl      put_hex
        bl      newline
        b       loop

op_write:
        mov     x0, x24
        mov     x1, x25
        mov     w2, w23
        bl      store
        b       loop

op_dump:
        mov     x0, x22
        bl      label
        mov     x27, x24
        mov     x28, x25
1:      cbz     x28, 2f
        ldrb    w0, [x27], #1
        mov     w1, #2
        bl      put_hex
        sub     x28, x28, #1
        b       1b
2:      bl      newline
        b       loop

op_copy:
        movz    x4, #0x0001, lsl #16
        add     x27, x19, x4
        add     x27, x27, #32
        add     x27, x27, x25
        mov     x28, x26
1:      cbz     x28, 2f
        ldrb    w0, [x27], #1
        strb    w0, [x24], #1
        sub     x28, x28, #1
        b       1b
2:      b       loop

op_fill:
        mov     x27, x24
        mov     x28, x25
1:      cbz     x28, 2f
        strb    w26, [x27], #1
        sub     x28, x28, #1
        b       1b
2:      b       loop

op_sleep:
        // wait a milliseconds on the virtual counter
        mrs     x27, cntfrq_el0
        mov     x28, x24
        mul     x27, x27, x28
        movz    x28, #1000
        udiv    x27, x27, x28          // ticks to wait
        mrs     x28, cntvct_el0
        add     x27, x27, x28          // end
1:      mrs     x28, cntvct_el0
        cmp     x28, x27
        b.lo    1b
        b       loop

op_halt:
        wfi
        b       op_halt

op_sum:
        mov     x0, x24
        mov     x1, x25
        bl      sum
        mov     x1, x0
        mov     x0, x22
        bl      value
        b       loop

op_check_zero:
        mov     x27, x24
        mov     x28, x25              // length
        mov     x7, #8
        // scan in 8-byte steps while a full word fits and is zero
        mov     x6, #0
1:      sub     x5, x25, x6
        cmp     x5, #8
        b.lo    3f
        add     x4, x24, x6
        ldr     x4, [x4]
        cbnz    x4, 4f
        add     x6, x6, #8
        b       1b
3:      // tail bytes
        cmp     x6, x25
        b.hs    5f
        add     x4, x24, x6
        ldrb    w4, [x4]
        cbnz    w4, 4f
        add     x6, x6, #1
        b       3b
4:      mov     x0, x22
        adr     x1, m_nonzero
        bl      report
        b       loop
5:      mov     x0, x22
        adr     x1, m_ok
        bl      report
        b       loop

// INFO: what the monitor handed the guest in the device tree: the FDT magic,
// the /chosen bootargs and initrd window and the /memory range, in that order.
op_info:
        adr     x1, fdt_ptr
        ldr     x27, [x1]               // device tree address from x0 at entry
        cbz     x27, info_none
        ldr     w0, [x27]
        rev     w0, w0
        movz    w4, #0xfeed
        movk    w4, #0xd00d, lsl #16
        cmp     w0, w4
        b.ne    info_none
        adr     x1, info_state
        stp     xzr, xzr, [x1]          // bootargs, initrd start
        stp     xzr, xzr, [x1, #16]     // initrd end, memory address
        str     xzr, [x1, #32]          // memory size
        ldr     w5, [x27, #8]
        rev     w5, w5
        add     x28, x27, x5            // structure block
        ldr     w5, [x27, #12]
        rev     w5, w5
        add     x15, x27, x5            // strings block
        mov     x16, #0                 // inside a memory node: 0 none yet
info_token:
        ldr     w0, [x28]
        rev     w0, w0
        cmp     w0, #1
        b.eq    info_node
        cmp     w0, #2
        b.eq    info_end_node
        cmp     w0, #3
        b.eq    info_prop
        cmp     w0, #4
        b.eq    info_nop
        b       info_print              // END (9) or anything else
info_nop:
        add     x28, x28, #4
        b       info_token
info_node:
        add     x28, x28, #4
        mov     x16, #0
1:      ldrb    w0, [x28], #1
        cbnz    w0, 1b
        add     x28, x28, #3
        bic     x28, x28, #3
        b       info_token
info_end_node:
        add     x28, x28, #4
        mov     x16, #0
        b       info_token
info_prop:
        ldr     w1, [x28, #4]
        rev     w1, w1                  // property length
        ldr     w2, [x28, #8]
        rev     w2, w2                  // name offset
        add     x3, x15, x2
        add     x17, x28, #12           // property data
        add     x4, x17, x1
        add     x4, x4, #3
        bic     x4, x4, #3
        mov     x28, x4
        adr     x0, p_bootargs
        bl      streq
        cbz     x0, ip_initrd_start
        adr     x4, info_state
        str     x17, [x4]
        b       info_token
ip_initrd_start:
        adr     x0, p_initrd_start
        bl      streq
        cbz     x0, ip_initrd_end
        bl      be_value
        adr     x4, info_state
        str     x0, [x4, #8]
        b       info_token
ip_initrd_end:
        adr     x0, p_initrd_end
        bl      streq
        cbz     x0, ip_device_type
        bl      be_value
        adr     x4, info_state
        str     x0, [x4, #16]
        b       info_token
ip_device_type:
        adr     x0, p_device_type
        bl      streq
        cbz     x0, ip_reg
        cmp     x1, #7
        b.ne    info_token
        adr     x0, p_memory
        mov     x2, #0
3:      ldrb    w3, [x17, x2]
        ldrb    w4, [x0, x2]
        cmp     w3, w4
        b.ne    info_token
        add     x2, x2, #1
        cmp     x2, #7
        b.lo    3b
        mov     x16, #1
        b       info_token
ip_reg:
        adr     x0, p_reg
        bl      streq
        cbz     x0, info_token
        cmp     x16, #1
        b.ne    info_token
        cmp     x1, #16
        b.ne    info_token
        mov     x9, x17
        mov     x1, #8
        bl      be_value
        adr     x6, info_state
        str     x0, [x6, #24]
        add     x17, x9, #8
        mov     x1, #8
        bl      be_value
        adr     x6, info_state
        str     x0, [x6, #32]
        b       info_token
info_print:
        mov     x0, x22
        bl      label
        adr     x0, m_protocol_dtb
        bl      puts
        movz    x0, #0xfeed
        movk    x0, #0xd00d, lsl #16
        bl      put_num
        bl      newline
        mov     x0, x22
        bl      label
        adr     x0, m_command
        bl      puts
        adr     x4, info_state
        ldr     x0, [x4]
        cbz     x0, 1f
        bl      put_q
1:      bl      newline
        mov     x0, x22
        bl      label
        adr     x0, m_initrd
        bl      puts
        adr     x4, info_state
        ldr     x27, [x4, #8]           // initrd start
        ldr     x28, [x4, #16]          // initrd end
        subs    x28, x28, x27           // length
        b.lo    info_initrd_zero
        cbz     x28, info_initrd_zero
        mov     x0, x28
        bl      put_num
        mov     w0, #0x20
        bl      putc
        mov     x0, x27
        mov     x1, x28
        bl      sum
        bl      put_num
        b       info_initrd_done
info_initrd_zero:
        mov     x0, #0
        bl      put_num
        mov     w0, #0x20
        bl      putc
        mov     x0, #0
        bl      put_num
info_initrd_done:
        bl      newline
        mov     x0, x22
        bl      label
        adr     x0, m_memory
        bl      puts
        adr     x4, info_state
        ldr     x0, [x4, #24]
        bl      put_num
        mov     w0, #0x20
        bl      putc
        adr     x4, info_state
        ldr     x0, [x4, #32]
        bl      put_num
        mov     w0, #0x20
        bl      putc
        mov     x0, #1
        bl      put_num
        bl      newline
        b       loop
info_none:
        mov     x0, x22
        adr     x1, m_arm64
        bl      report
        b       loop

// streq: x0 = constant string, x3 = property name -> w0 = 1 when equal
streq:
        mov     x4, x0
        mov     x5, x3
1:      ldrb    w2, [x4], #1
        ldrb    w6, [x5], #1
        cmp     w2, w6
        b.ne    2f
        cbz     w2, 3f
        b       1b
3:      mov     w0, #1
        ret
2:      mov     w0, #0
        ret

// be_value: x17 = data, x1 = length -> x0 = the big-endian value. Read
// byte by byte: with the MMU off memory is Device, where a multi-byte load
// of an unaligned address faults.
be_value:
        mov     x0, #0
        mov     x2, #0
1:      cmp     x2, x1
        b.hs    2f
        ldrb    w3, [x17, x2]
        lsl     x0, x0, #8
        orr     x0, x0, x3
        add     x2, x2, #1
        b       1b
2:      ret

// put_q: x0 = NUL-terminated string, printable characters as they are and the
// rest as dots, like the probe's quote.
put_q:
        stp     x29, x30, [sp, #-16]!
        mov     x29, sp
        mov     x7, x0
1:      ldrb    w0, [x7], #1
        cbz     w0, 2f
        cmp     w0, #32
        b.lo    3f
        cmp     w0, #127
        b.lo    4f
3:      mov     w0, #46
4:      bl      putc
        b       1b
2:      ldp     x29, x30, [sp], #16
        ret

// START_CPU: bring up processor a with PSCI CPU_ON and wait up to a second for
// its entry to report ready.
op_start_cpu:
        mov     x27, x24                // target id
        mov     x0, #40
        madd    x9, x27, x0, xzr
        adr     x1, work
        add     x9, x1, x9
        str     xzr, [x9]               // ready = 0
        movz    w0, #0x0003
        movk    w0, #0xc400, lsl #16    // PSCI CPU_ON_64
        mov     x1, x27                 // target affinity
        adr     x2, cpu_entry
        mov     x3, x27                 // context: the processor id
        hvc     #0
        mrs     x6, cntfrq_el0
        mrs     x7, cntvct_el0
        add     x6, x6, x7
1:      ldr     x10, [x9]
        cbnz    x10, 2f
        mrs     x11, cntvct_el0
        cmp     x11, x6
        b.lo    1b
        mov     x0, x22
        adr     x1, m_timeout
        bl      report
        b       loop
2:      mov     x0, x22
        adr     x1, m_ok
        bl      report
        b       loop

// The entry of a started processor: report ready, then wait for a run request
// from RUN_CPU and add one to the word at its address count times.
cpu_entry:
        adr     x19, work
        mov     x1, #40
        madd    x19, x0, x1, x19        // &work[id]
        mov     x2, #1
        str     x2, [x19]               // ready = 1
        mov     x20, #0                 // requests taken
1:      ldr     x3, [x19, #8]           // go
        cmp     x3, x20
        b.eq    1b
        mov     x20, x3
        ldr     x4, [x19, #24]          // address
        ldr     x5, [x19, #32]          // count
3:      cbz     x5, 4f
        ldr     x6, [x4]
        add     x6, x6, #1
        str     x6, [x4]
        subs    x5, x5, #1
        b.ne    3b
4:      str     x20, [x19, #16]         // done = requests taken
        b       1b

// RUN_CPU: make processor a add one to the word at b, c times.
op_run_cpu:
        adr     x9, work
        mov     x0, #40
        madd    x9, x24, x0, x9
        ldr     x1, [x9]                // ready
        cbz     x1, 1f
        str     x25, [x9, #24]
        str     x26, [x9, #32]
        ldr     x2, [x9, #8]
        add     x2, x2, #1
        str     x2, [x9, #8]            // take one more request
        b       loop
1:      mov     x0, x22
        adr     x1, m_absent
        bl      report
        b       loop

op_repeat:
        movz    x4, #0x0001, lsl #16
        add     x27, x19, x4
        add     x27, x27, #32
        add     x27, x27, x26
        ldrb    w28, [x27]
        cmp     x28, x25
        b.hs    1f
        add     w28, w28, #1
        strb    w28, [x27]
        // jump back to op index a
        add     x20, x19, #32
        add     x20, x20, x24, lsl #5
        b       loop
1:      strb    wzr, [x27]
        b       loop

op_order:
        ldr     x27, [x24]
        ldr     x28, [x25]
        cmp     x27, x28
        b.hi    1f
        mov     x0, x22
        adr     x1, m_ok
        bl      report
        b       loop
1:      mov     x0, x22
        adr     x1, m_bad
        bl      report
        b       loop

op_match:
        movz    x4, #0x0001, lsl #16
        add     x27, x19, x4
        add     x27, x27, #32
        add     x27, x27, x25         // blob + b
        mov     x28, #0               // i
1:      cmp     x28, x26
        b.hs    2f
        add     x4, x24, x28
        ldrb    w4, [x4]
        add     x5, x27, x28
        ldrb    w5, [x5]
        cmp     w4, w5
        b.ne    3f
        add     x28, x28, #1
        b       1b
2:      mov     x0, x22
        adr     x1, m_ok
        bl      report
        b       loop
3:      mov     x0, x22
        adr     x1, m_differs
        bl      report
        b       loop

op_add:
        ldr     x27, [x24]
        add     x27, x27, x25
        str     x27, [x24]
        b       loop

op_processor:
        mrs     x1, mpidr_el1
        mov     x0, x22
        bl      value
        b       loop

op_pattern:
        mov     x27, x24
        mov     x28, #0
1:      cmp     x28, x25
        b.hs    2f
        add     x4, x24, x28
        mov     x0, x26
        mov     x1, x4
        bl      pattern
        add     x4, x24, x28
        str     x0, [x4]
        add     x28, x28, #8
        b       1b
2:      b       loop

op_check_pattern:
        mov     x28, #0
1:      cmp     x28, x25
        b.hs    2f
        add     x4, x24, x28
        mov     x0, x26
        mov     x1, x4
        bl      pattern
        add     x4, x24, x28
        ldr     x5, [x4]
        cmp     x5, x0
        b.ne    3f
        add     x28, x28, #8
        b       1b
2:      mov     x0, x22
        adr     x1, m_ok
        bl      report
        b       loop
3:      mov     x0, x22
        adr     x1, m_wrong
        bl      report
        b       loop

// PSCI call: x0 = a, x1 = b, x2 = c, x3 = 0 -> returns x0
op_psci:
        mov     x0, x24
        mov     x1, x25
        mov     x2, x26
        mov     x3, #0
        hvc     #0
        mov     x1, x0
        mov     x0, x22
        bl      value
        b       loop

// SYSREAD: index a -> value(tag, v)
op_sysread:
        mov     x27, x24
        cmp     x27, #0
        b.ne    1f
        mrs     x1, mpidr_el1
        b       op_sysread_done
1:      cmp     x27, #1
        b.ne    2f
        mrs     x1, midr_el1
        b       op_sysread_done
2:      cmp     x27, #2
        b.ne    3f
        mrs     x1, cntfrq_el0
        b       op_sysread_done
3:      cmp     x27, #3
        b.ne    4f
        mrs     x1, cntvct_el0
        b       op_sysread_done
4:      cmp     x27, #4
        b.ne    5f
        mrs     x1, tpidr_el1
        b       op_sysread_done
5:      cmp     x27, #5
        b.ne    6f
        mrs     x1, currentel
        lsr     x1, x1, #2
        b       op_sysread_done
6:      cmp     x27, #6
        b.ne    7f
        mrs     x1, daif
        b       op_sysread_done
7:      cmp     x27, #7
        b.ne    8f
        mrs     x1, sctlr_el1
        b       op_sysread_done
8:      cmp     x27, #8
        b.ne    9f
        mrs     x1, cntv_ctl_el0
        b       op_sysread_done
9:      cmp     x27, #9
        b.ne    10f
        mrs     x1, cntv_cval_el0
        b       op_sysread_done
10:     cmp     x27, #10
        b.ne    11f
        mrs     x1, id_aa64mmfr4_el1
        b       op_sysread_done
11:     mov     x1, #0xffffffffffffffff
op_sysread_done:
        mov     x0, x22
        bl      value
        b       loop

// SYSWRITE: index a, value b
op_syswrite:
        mov     x27, x24
        mov     x28, x25
        cmp     x27, #4
        b.ne    1f
        msr     tpidr_el1, x28
        b       loop
1:      cmp     x27, #8
        b.ne    2f
        msr     cntv_ctl_el0, x28
        b       loop
2:      cmp     x27, #9
        b.ne    3f
        msr     cntv_cval_el0, x28
        b       loop
3:      b       loop

// UART read: wait a ms for one byte from the serial port in x13
op_uart_read:
        mrs     x28, cntfrq_el0
        mul     x28, x28, x24
        movz    x4, #1000
        udiv    x28, x28, x4
        mrs     x4, cntvct_el0
        add     x28, x28, x4
        cbnz    x14, 12f
1:      ldrb    w4, [x13, #5]           // 16550 line status: DR (bit 0)
        tbnz    w4, #0, 2f
        mrs     x4, cntvct_el0
        cmp     x4, x28
        b.lo    1b
        mov     x0, x22
        adr     x1, m_timeout
        bl      report
        b       loop
2:      ldrb    w1, [x13]
        mov     x0, x22
        bl      value
        b       loop
12:     ldr     w4, [x13, #0x18]
        tbnz    w4, #4, 13f             // PL011: RXFE clear
        mrs     x4, cntvct_el0
        cmp     x4, x28
        b.lo    12b
        mov     x0, x22
        adr     x1, m_timeout
        bl      report
        b       loop
13:     ldr     w1, [x13]
        mov     x0, x22
        bl      value
        b       loop

// COUNTER: store CNTVCT_EL0 at a
op_counter:
        mrs     x27, cntvct_el0
        str     x27, [x24]
        b       loop

// IRQ_COUNT: report how often interrupt id a was delivered.
op_irq_count:
        and     x1, x24, #255
        adr     x2, irq_counts
        add     x2, x2, x1, lsl #3
        ldr     x1, [x2]
        mov     x0, x22
        bl      value
        b       loop

// IRQ_CLEAR: forget deliveries of interrupt id a.
op_irq_clear:
        and     x1, x24, #255
        adr     x2, irq_counts
        add     x2, x2, x1, lsl #3
        str     xzr, [x2]
        b       loop

// IRQ_WAIT: wait up to c milliseconds until interrupt id a was delivered b times.
op_irq_wait:
        and     x4, x24, #255
        adr     x5, irq_counts
        add     x5, x5, x4, lsl #3
        mrs     x6, cntfrq_el0
        mul     x6, x6, x26
        movz    x7, #1000
        udiv    x6, x6, x7
        mrs     x7, cntvct_el0
        add     x6, x6, x7              // deadline
1:      ldr     x7, [x5]
        cmp     x7, x25
        b.hs    2f
        mrs     x8, cntvct_el0
        cmp     x8, x6
        b.lo    1b
        mov     x0, x22
        adr     x1, m_timeout
        bl      report
        b       loop
2:      mov     x0, x22
        adr     x1, m_ok
        bl      report
        b       loop

// TIMER: arm the EL1 virtual timer (PPI 27) for a ticks of the 24 MHz counter
// after now, periodic when c is not zero; a zero stops it. The handler moves
// the timer on so the interrupt line drops.
op_timer:
        cbnz    x24, 1f
        msr     daifset, #2             // keep a late delivery out of the count
        msr     cntv_ctl_el0, xzr       // ENABLE = 0
        adr     x2, timer_mode
        str     xzr, [x2]
        msr     daifclr, #2
        b       loop
1:      bl      gic_enable
        adr     x2, timer_interval
        str     x24, [x2]
        adr     x2, timer_mode
        mov     x3, #1
        mov     x4, #2
        cmp     x26, #0
        csel    x3, x4, x3, ne
        str     x3, [x2]
        mrs     x3, cntvct_el0
        add     x3, x3, x24
        msr     cntv_cval_el0, x3
        mov     x3, #1                  // ENABLE = 1, IMASK = 0
        msr     cntv_ctl_el0, x3
        b       loop

// gic_enable: bring up the GICv3 distributor, the CPU0 redistributor's PPI 27
// and the EL1 CPU interface, then unmask IRQ.
gic_enable:
        movz    x0, #0x0000
        movk    x0, #0x3fff, lsl #16    // GICD at 0x3fff0000
        mov     w1, #0x13               // ARE_NS, EnableGrp1A, EnableGrp1
        str     w1, [x0]
        movz    x0, #0x0000
        movk    x0, #0x3dff, lsl #16    // CPU0 redistributor at 0x3dff0000
        ldr     w1, [x0, #0x14]         // GICR_WAKER
        bic     w1, w1, #2              // ProcessorSleep = 0
        str     w1, [x0, #0x14]
        movz    x2, #0x4240
        movk    x2, #0xf, lsl #16     // one million turns
2:      ldr     w1, [x0, #0x14]
        tst     w1, #4                  // ChildrenAsleep
        b.eq    3f
        subs    x2, x2, #1
        b.ne    2b
3:      movz    x0, #0x0000
        movk    x0, #0x3e00, lsl #16    // its SGI frame at 0x3e000000
        movn    w1, #0                  // Group 1
        str     w1, [x0, #0x80]         // GICR_IGROUPR0
        mov     w1, #0x08000000         // bit 27: EL1 virtual timer
        str     w1, [x0, #0x100]        // GICR_ISENABLER0
        // The virtio-mmio SPIs 2 to 9 (intids 34 to 41) on the distributor:
        // group 1, enabled, priority 0 and routed to CPU0.
        movz    x0, #0x0000
        movk    x0, #0x3fff, lsl #16    // GICD at 0x3fff0000
        movn    w1, #0
        str     w1, [x0, #0x84]         // GICD_IGROUPR1: intids 32 to 63
        movz    w1, #0xaaaa             // edge for each pair of the 16 SPIs
        movk    w1, #0xaaaa, lsl #16
        str     w1, [x0, #0xc04]        // GICD_ICFGR1: intids 32 to 47 edge triggered
        movz    w1, #0x3fc              // bits 2 to 9
        str     w1, [x0, #0x104]        // GICD_ISENABLER1: intids 32 to 63
        movz    x2, #0x420
        add     x2, x0, x2              // GICD_IPRIORITYR32 at 0x420
        mov     x3, #16
        mov     w1, #0
4:      str     w1, [x2]
        add     x2, x2, #4
        subs    x3, x3, #1
        b.ne    4b
        movz    x2, #0x6110             // GICD_IROUTER34 at 0x6000 + 8 * 34
        add     x2, x0, x2
        mov     x3, #8
        mov     x1, #0
5:      str     x1, [x2]
        add     x2, x2, #8
        subs    x3, x3, #1
        b.ne    5b
        dsb     sy
        isb
        mrs     x0, icc_sre_el1
        orr     x0, x0, #1
        msr     icc_sre_el1, x0
        isb
        mov     x0, #255
        msr     icc_pmr_el1, x0
        msr     icc_bpr1_el1, xzr
        msr     icc_ctlr_el1, xzr
        mov     x0, #1
        msr     icc_igrpen1_el1, x0
        isb
        msr     daifclr, #2
        ret

// The EL1 IRQ handler: count the interrupt id, then move the virtual timer on:
// a periodic timer advances to its next deadline, a one-shot timer stops.
irq_handler:
        stp     x0, x1, [sp, #-16]!
        stp     x2, x3, [sp, #-16]!
        mrs     x0, icc_iar1_el1
        and     w1, w0, #0x3ff
        cmp     w1, #1023               // spurious
        b.eq    9f
        cmp     w1, #255
        b.hi    9f
        adr     x2, irq_counts
        add     x2, x2, x1, lsl #3
        ldr     x3, [x2]
        add     x3, x3, #1
        str     x3, [x2]
        cmp     w1, #27
        b.ne    8f
        adr     x2, timer_mode
        ldr     x3, [x2]
        cmp     x3, #2
        b.ne    7f
        adr     x2, timer_interval
        ldr     x3, [x2]
        mrs     x2, cntv_cval_el0
        add     x2, x2, x3
        msr     cntv_cval_el0, x2
        b       8f
7:      msr     cntv_ctl_el0, xzr
8:      msr     icc_eoir1_el1, x0
9:      ldp     x2, x3, [sp], #16
        ldp     x0, x1, [sp], #16
        eret

// deadline: x0 = milliseconds -> x0 = the deadline on the virtual counter
deadline:
        mrs     x1, cntfrq_el0
        mul     x1, x1, x0
        movz    x2, #1000
        udiv    x1, x1, x2
        mrs     x2, cntvct_el0
        add     x0, x1, x2
        ret

// WAIT_MEMORY: wait until the width-byte value at a equals b, up to c ms.
op_wait_memory:
        mov     x0, x26
        bl      deadline
        mov     x27, x0
1:      mov     x0, x24
        mov     w1, w23
        bl      load
        cmp     x0, x25
        b.eq    2f
        mrs     x0, cntvct_el0
        cmp     x0, x27
        b.lo    1b
        mov     x0, x22
        adr     x1, m_timeout
        bl      report
        b       loop
2:      mov     x0, x22
        adr     x1, m_ok
        bl      report
        b       loop

// WAIT_CHANGE: wait until the width-byte value at a is not b, up to c ms.
op_wait_change:
        mov     x0, x26
        bl      deadline
        mov     x27, x0
1:      mov     x0, x24
        mov     w1, w23
        bl      load
        cmp     x0, x25
        b.ne    2f
        mrs     x0, cntvct_el0
        cmp     x0, x27
        b.lo    1b
        mov     x0, x22
        adr     x1, m_timeout
        bl      report
        b       loop
2:      mov     x0, x22
        adr     x1, m_ok
        bl      report
        b       loop

// WAIT_SAME: wait until both width-byte values hold the same value; reports
// only a timeout.
op_wait_same:
        mov     x0, x26
        bl      deadline
        mov     x27, x0
1:      mov     x0, x24
        mov     w1, w23
        bl      load
        mov     x28, x0
        mov     x0, x25
        mov     w1, w23
        bl      load
        cmp     x28, x0
        b.eq    loop
        mrs     x0, cntvct_el0
        cmp     x0, x27
        b.lo    1b
        mov     x0, x22
        adr     x1, m_timeout
        bl      report
        b       loop

// WAIT_REACH: wait until the signed 16-bit value at a reaches b, up to c ms.
op_wait_reach:
        mov     x0, x26
        bl      deadline
        mov     x27, x0
1:      ldrh    w0, [x24]
        sub     w0, w0, w25
        sxth    w0, w0
        cmp     w0, #0
        b.ge    2f
        mrs     x0, cntvct_el0
        cmp     x0, x27
        b.lo    1b
        mov     x0, x22
        adr     x1, m_timeout
        bl      report
        b       loop
2:      mov     x0, x22
        adr     x1, m_ok
        bl      report
        b       loop

// MOVE: copy c bytes from b to a.
op_move:
        mov     x27, x24
        mov     x28, x25
        mov     x9, x26
1:      cbz     x9, 2f
        ldrb    w0, [x28], #1
        strb    w0, [x27], #1
        sub     x9, x9, #1
        b       1b
2:      b       loop

op_report:
        mov     x0, x1
        mov     x1, x2
        bl      report
        b       loop

done:
        adr     x0, m_end
        bl      puts
        movz    x0, #0x0008
        movk    x0, #0x8400, lsl #16
        hvc     #0
1:      wfi
        b       1b

// putn: x0 = address, x1 = count
putn:
        stp     x29, x30, [sp, #-32]!
        mov     x29, sp
        stp     x0, x1, [sp, #16]
1:      ldr     x1, [sp, #24]
        cbz     x1, 2f
        ldr     x2, [sp, #16]
        ldrb    w0, [x2], #1
        str     x2, [sp, #16]
        bl      putc
        sub     x1, x1, #1
        str     x1, [sp, #24]
        b       1b
2:      ldp     x29, x30, [sp], #32
        ret

// ---------------------------------------------------------------- data

        .balign 8
hexdigits:
        .ascii  "0123456789abcdef"
m_probe:        .asciz "probe\n"
m_end:          .asciz "end"
m_ok:           .asciz "ok"
m_bad:          .asciz "bad"
m_unknown:      .asciz "unknown"
m_differs:      .asciz "differs"
m_wrong:        .asciz "wrong"
m_nonzero:      .asciz "nonzero"
m_timeout:      .asciz "timeout"
m_absent:       .asciz "absent"
m_arm64:        .asciz "protocol arm64"
m_protocol_dtb: .asciz "protocol dtb "
m_command:      .asciz "command "
m_initrd:       .asciz "initrd "
m_memory:       .asciz "memory "
p_bootargs:     .asciz "bootargs"
p_initrd_start: .asciz "linux,initrd-start"
p_initrd_end:   .asciz "linux,initrd-end"
p_device_type:  .asciz "device_type"
p_reg:          .asciz "reg"
p_memory:       .asciz "memory"

        .balign 8
timer_interval: .quad   0
timer_mode:     .quad   0
irq_counts:     .space  256 * 8
fdt_ptr:        .quad   0
work:           .space  8 * 40         // ready, go, done, address, count per processor
info_state:     .space  40              // bootargs, initrd start/end, memory addr/size

        .balign 2048
vectors:
        .balign 0x80
        b       vectors_hang
        .balign 0x80
        b       vectors_hang
        .balign 0x80
        b       vectors_hang
        .balign 0x80
        b       vectors_hang
        .balign 0x80
        b       vectors_hang
        .balign 0x80
        b       irq_handler
        .balign 0x80
        b       vectors_hang
        .balign 0x80
        b       vectors_hang
        .balign 0x80
        b       vectors_hang
        .balign 0x80
        b       vectors_hang
        .balign 0x80
        b       vectors_hang
        .balign 0x80
        b       vectors_hang
        .balign 0x80
        b       vectors_hang
        .balign 0x80
        b       vectors_hang
        .balign 0x80
        b       vectors_hang
        .balign 0x80
        b       vectors_hang
vectors_hang:
        b       vectors_hang

        .balign 4096
        .org    0x8000
script:
        .ascii  "XVMM-PROBE-ARM64"
        .quad   0                       // count
        .quad   0                       // reserved
        .space  2048 * 32               // operations
        .space  131072                  // blob
