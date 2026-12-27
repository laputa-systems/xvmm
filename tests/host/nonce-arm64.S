.text
    ldr x0, 1f
    hvc #0
1:  .incbin "challenge"
    .space 16368
