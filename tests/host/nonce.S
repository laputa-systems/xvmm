.section .note.Xen,"a",@note
.balign 4
.long 4,4,18
.asciz "Xen"
.long _start

.text
.code32
.global _start
_start:
    mov $0x3f8, %dx
    mov $challenge, %esi
    mov $33, %ecx
1:  lodsb
    out %al, %dx
    loop 1b
    mov $0xfe, %al
    out %al, $0x64
    hlt
challenge:
    .incbin "challenge"
    .byte 10
