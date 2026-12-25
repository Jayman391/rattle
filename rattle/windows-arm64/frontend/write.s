// W0 is a one-based index. Each record holds its byte length and UTF-8 bytes.
// This adapter lies outside the model. Fail with an exit status outside u8
// if stdout is unavailable, WriteFile fails or the write is short.
.seh_proc write_message
write_message:
    stp x29,x30,[sp,#-48]!
    .seh_save_fplr_x 48
    mov x29,sp
    .seh_set_fp
    .seh_endprologue
    sub w0,w0,#1
    str w0,[sp,#16]
    mov w0,#-11
    bl GetStdHandle
    adrp x1, messages
    add x1,x1,:lo12:messages
    ldr w2,[sp,#16]
    add x1,x1,x2,lsl #8
    ldrb w2,[x1],#1
    str w2,[sp,#20]
    add x3,sp,#24
    mov x4,xzr
    bl WriteFile
    cbz w0,.Lfailed
    ldr w0,[sp,#24]
    ldr w1,[sp,#20]
    cmp w0,w1
    b.ne .Lfailed
    // Match the model's post-call register values.
    mov w0,wzr
    mov w1,wzr
    .seh_startepilogue
    ldp x29,x30,[sp],#48
    .seh_save_fplr_x 48
    .seh_endepilogue
    ret
.Lfailed:
    mov w0,#256
    bl ExitProcess
    brk #0
.seh_endproc
.section .rdata,"dr"
.p2align 3
messages:
