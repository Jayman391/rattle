// Normal-return ABI probe. Reserve a separate frame for the caller's
// original values. X18 is the Windows platform register, read only here.
.text
.p2align 2
.globl checked_call
checked_call:
    stp x29, x30, [sp, #-176]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    stp d8,  d9,  [sp, #96]
    stp d10, d11, [sp, #112]
    stp d12, d13, [sp, #128]
    stp d14, d15, [sp, #144]
    str x18, [sp, #160]
    .irp n,19,20,21,22,23,24,25,26,27,28
        mov x\n, #-\n
    .endr
    .irp n,8,9,10,11,12,13,14,15
        mov x9, #-\n
        fmov d\n, x9
    .endr
    bl kernel_adler32
    cmp sp, x29
    b.ne .Lbad
    ldr x9, [sp, #160]
    cmp x9, x18
    b.ne .Lbad
    .irp n,19,20,21,22,23,24,25,26,27,28
        cmn x\n, #\n
        b.ne .Lbad
    .endr
    .irp n,8,9,10,11,12,13,14,15
        fmov x9, d\n
        cmn x9, #\n
        b.ne .Lbad
    .endr
    mov w0, w0
    b .Lrestore
.Lbad:
    mov x0, #-1
.Lrestore:
    ldp d14, d15, [sp, #144]
    ldp d12, d13, [sp, #128]
    ldp d10, d11, [sp, #112]
    ldp d8,  d9,  [sp, #96]
    ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #176
    ret
