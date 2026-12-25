target triple = "aarch64-w64-windows-gnu"
declare void @llvm.trap()
declare void @llvm.memmove.p0.p0.i64(ptr, ptr, i64, i1 immarg)
declare ptr @rt_alloc(i64)
declare void @rt_reserve(ptr, i64, i64)
declare void @rt_append(ptr, ptr, i64, i64)
declare i32 @kernel_adler32(ptr, i64)
declare i32 @memcmp(ptr, ptr, i64)

define internal i1 @equal_bytes(ptr %p, i64 %m, ptr %q, i64 %n) {
  %same = icmp eq i64 %m, %n
  br i1 %same, label %compare, label %different
different:
  ret i1 false
compare:
  %cmp = call i32 @memcmp(ptr %p, ptr %q, i64 %n)
  %ok = icmp eq i32 %cmp, 0
  ret i1 %ok
}

; These C ABI entry points use the private by-address calling convention.
define i64 @VARIANT_bound(i64 %n) {
  %arg = alloca i64
  store i64 %n, ptr %arg
  %result = alloca i64
  call void @rt_zip.compress_bound(ptr %result, ptr %arg)
  %r = load i64, ptr %result
  ret i64 %r
}

define i64 @VARIANT_encode(ptr %input, i8 %level, ptr %output, i32 %raw) {
  %arg = alloca i8
  store i8 %level, ptr %arg
  %result = alloca i64
  %c = icmp ne i32 %raw, 0
  br i1 %c, label %deflate, label %zlib
deflate:
  call void @rt_codec.deflate(ptr %result, ptr %input, ptr %arg, ptr %output)
  br label %done
zlib:
  call void @rt_zip.compress(ptr %result, ptr %input, ptr %arg, ptr %output)
  br label %done
done:
  %n = load i64, ptr %result
  ret i64 %n
}

; Success returns the decoded length. -1 = invalid and -2 = insufficient room.
define i64 @VARIANT_decode(ptr %input, ptr %output, i32 %raw, ptr %consumed) {
  %a = alloca {i8,{i64,i64},%rt_common.Error}
  %b = alloca {i8,i64,%rt_common.Error}
  %c = icmp ne i32 %raw, 0
  br i1 %c, label %inflate, label %zlib
inflate:
  call void @rt_codec.inflate(ptr %a, ptr %input, ptr %output)
  %used = getelementptr {i8,{i64,i64},%rt_common.Error}, ptr %a, i32 0, i32 1, i32 1
  %bytes = load i64, ptr %used
  store i64 %bytes, ptr %consumed
  %error_a = getelementptr {i8,{i64,i64},%rt_common.Error}, ptr %a, i32 0, i32 2
  br label %done
zlib:
  call void @rt_zip.decompress(ptr %b, ptr %input, ptr %output)
  %error_b = getelementptr {i8,i64,%rt_common.Error}, ptr %b, i32 0, i32 2
  br label %done
done:
  %res = phi ptr [%a, %inflate], [%b, %zlib]
  %err = phi ptr [%error_a, %inflate], [%error_b, %zlib]
  %tag = load i8, ptr %res
  %ok = icmp eq i8 %tag, 1
  br i1 %ok, label %success, label %failed
success:
  %len = getelementptr {i8,i64}, ptr %res, i32 0, i32 1
  %n = load i64, ptr %len
  ret i64 %n
failed:
  %kind = load i8, ptr %err
  %code = zext i8 %kind to i64
  %neg = sub i64 0, %code
  ret i64 %neg
}
