.text
.p2align 2
.globl probe
.globl probe_end
.seh_proc probe
probe:
    stp x29, x30, [sp, #-64]!
    .seh_save_fplr_x 64
    mov x29, sp
    .seh_set_fp
    .seh_endprologue
    str w0, [sp, #16]
    str w1, [sp, #20]
    ldr w2, [sp, #16]
    ldr w3, [sp, #20]
    cmp w2, w3
    b.lt .Lless
    mul w4, w2, w3
    b .Lmix
.Lless:
    sub w4, w2, w3
.Lmix:
    dup v0.2d, x0
    dup v1.2d, x1
    add v2.16b, v0.16b, v1.16b
    eor v3.16b, v2.16b, v0.16b
    addv s3, v3.4s
    fmov w5, s3
    add w0, w4, w5
    .seh_startepilogue
    ldp x29, x30, [sp], #64
    .seh_save_fplr_x 64
    .seh_endepilogue
    ret
.seh_endproc
probe_end:
