use super::*;

pub(super) fn size(t: &Ty) -> String {
    format!(
        "ptrtoint (ptr getelementptr ({}, ptr null, i64 1) to i64)",
        t.ir()
    )
}
impl Gen<'_> {
    pub(super) fn fill(&mut self, x: &V, p: &str, n: &str) {
        let id = self.id();
        let t = x.0.ir();
        let val = self.read(x);
        self.inst(format!(
            "br label %start{id}
start{id}:
  br label %loop{id}
loop{id}:
  %i{id} = phi i64 [0, %start{id}], [%inc{id}, %write{id}]
  %stop{id} = icmp eq i64 %i{id}, {n}
  br i1 %stop{id}, label %filled{id}, label %write{id}
write{id}:
  %p{id} = getelementptr {t}, ptr {p}, i64 %i{id}
  store {t} {val}, ptr %p{id}, align 1
  %inc{id} = add i64 %i{id}, 1
  br label %loop{id}
filled{id}:"
        ));
    }
    pub(super) fn reserve(&mut self, v: &V, el: &Ty, n: &str) {
        self.inst(format!(
            "call void @rt_reserve(ptr {}, i64 {n}, i64 {})",
            v.1,
            size(el)
        ));
    }
    pub(super) fn append(&mut self, v: &V, t: &Ty, p: &str, n: &str) {
        let Vector(el) = &v.0 else {
            panic!("append to non-vector")
        };
        self.unify(el, t);
        self.inst(format!(
            "call void @rt_append(ptr {}, ptr {p}, i64 {n}, i64 {})",
            v.1,
            size(el)
        ));
    }
    pub(super) fn splat(&mut self, x: V, n: usize) -> V {
        let w = self.actual(&x.0).width();
        let ty = Simd(w, n);
        let t = ty.ir();
        let val = self.read(&x);
        let one = self.reg(format!("insertelement {t} poison, i{w} {val}, i32 0"));
        let all = self.reg(format!(
            "shufflevector {t} {one}, {t} poison, <{n} x i32> zeroinitializer"
        ));
        self.value(ty, all)
    }
    pub(super) fn simd_new(&mut self, w: u32, n: usize, m: &str, x: V) -> V {
        let t = Simd(w, n);
        match m {
            "splat" => {
                self.unify(&x.0, &Int(w));
                self.splat(x, n)
            }
            "from_array" | "from_slice" => {
                let (el, p, len) = self.seq(&x);
                self.unify(&el, &Int(w));
                self.guard(format!("icmp uge i64 {len}, {n}"));
                let val = self.reg(format!("load {}, ptr {p}, align 1", t.ir()));
                self.value(t, val)
            }
            "from_le_bytes" => {
                let Simd(bits, lanes) = x.0 else {
                    panic!("expected byte vector")
                };
                assert_eq!(bits as usize * lanes, w as usize * n);
                V(t, x.1)
            }
            _ => panic!("unsupported SIMD operation {m}"),
        }
    }
    pub(super) fn method(&mut self, m: &syn::ExprMethodCall) -> V {
        let v = self.expr(&m.receiver);
        let base = self.deref(&v);
        let method = m.method.to_string();
        let id = method.as_str();
        if id == "map_or" {
            let Expr::Closure(c) = &m.args[1] else {
                panic!("expected closure")
            };
            let out = self.expr(&m.args[0]);
            let out = self.owned(&out);
            let n = self.id();
            let ready = self.tag(&base, 1);
            self.inst(format!(
                "br i1 {ready}, label %map{n}, label %mapped{n}\nmap{n}:"
            ));
            let old = self.names.clone();
            let Pat::Ident(i) = &c.inputs[0] else {
                panic!("closure parameter")
            };
            let d = self.field(&base, 1);
            self.names.insert(i.ident.to_string(), d);
            let result = self.expr(&c.body);
            self.copy(&out, &result);
            self.names = old;
            self.inst(format!("br label %mapped{n}\nmapped{n}:"));
            return out;
        }
        if id == "get_or_insert_with" {
            let Expr::Closure(c) = &m.args[0] else {
                panic!("expected closure")
            };
            let n = self.id();
            let ready = self.tag(&base, 1);
            self.inst(format!(
                "br i1 {ready}, label %use{n}, label %init{n}\ninit{n}:"
            ));
            let x = self.expr(&c.body);
            let d = self.field(&base, 1);
            self.copy(&d, &x);
            let tag = self.field(&base, 0);
            self.put(&tag, 1);
            self.inst(format!("br label %use{n}\nuse{n}:"));
            let d = self.field(&base, 1);
            return self.value(d.0.reference(), d.1);
        }
        let args: Vec<_> = m.args.iter().map(|x| self.expr(x)).collect();
        if let Named(name) = &base.0 {
            let key = format!("{name}::{id}");
            if self.w.funcs.contains_key(&key) {
                let mut all = vec![base];
                all.extend(args);
                return self.call(&key, None, all);
            }
        }
        let ty = &base.0;
        match id {
            "as_mut" if matches!(ty, Opt(_)) => {
                let tag = self.field(&base, 0);
                let d = self.field(&base, 1);
                let result = self.slot(Opt(Box::new(d.0.reference())));
                let dest = self.field(&result, 0);
                self.copy(&dest, &tag);
                let ptr = self.field(&result, 1);
                self.put(&ptr, d.1);
                result
            }
            "len" | "is_empty" => {
                let (_, _, n) = self.seq(&base);
                if id == "len" {
                    self.value(US, n)
                } else {
                    let c = self.reg(format!("icmp eq i64 {n}, 0"));
                    self.value(BOOL, c)
                }
            }
            "as_mut_slice" | "as_slice" => {
                let (t, p, len) = self.seq(&base);
                self.span(t, p, len)
            }
            "split_at" | "split_at_mut" => {
                self.unify(&args[0].0, &US);
                let cut = self.read(&args[0]);
                let a = self.sub(&base, "0".into(), Some(cut.clone()));
                let b = self.sub(&base, cut, None);
                self.tuple(&[a, b])
            }
            "fill" => {
                let (t, p, n) = self.seq(&base);
                self.unify(&args[0].0, &t);
                self.fill(&args[0], &p, &n);
                V(Unit, String::new())
            }
            "copy_from_slice" => {
                let (t, p, n) = self.seq(&base);
                let (a, q, len) = self.seq(&args[0]);
                self.unify(&t, &a);
                self.guard(format!("icmp eq i64 {n}, {len}"));
                let bytes = self.reg(format!("mul i64 {n}, {}", size(&t)));
                self.inst(format!(
                    "call void @llvm.memmove.p0.p0.i64(ptr {p}, ptr {q}, i64 {bytes}, i1 false)"
                ));
                V(Unit, String::new())
            }
            "truncate" => {
                self.unify(&args[0].0, &US);
                let len = self.field(&base, 1);
                let x = self.read(&len);
                let y = self.read(&args[0]);
                let n = self.intrinsic("i64", "llvm.umin.i64", &[("i64", &x), ("i64", &y)]);
                self.put(&len, n);
                V(Unit, String::new())
            }
            "push" => {
                self.append(&base, &args[0].0, &args[0].1, "1");
                V(Unit, String::new())
            }
            "extend_zeroed" => {
                self.unify(&args[0].0, &US);
                let n = self.read(&args[0]);
                let Vector(t) = ty else {
                    panic!("expected Vec")
                };
                self.append(&base, t, "null", &n);
                V(Unit, String::new())
            }
            "extend_from_slice" => {
                let (t, p, n) = self.seq(&args[0]);
                self.append(&base, &t, &p, &n);
                V(Unit, String::new())
            }
            "wrapping_neg" => {
                let x = self.read(&base);
                let y = self.reg(format!("sub {} 0, {x}", ty.ir()));
                self.value(ty.clone(), y)
            }
            "wrapping_shl" => {
                self.unify(&args[0].0, &Int(32));
                let shift = self.cast(args[0].clone(), ty.clone());
                let r = self.read(&shift);
                let l = self.read(&base);
                let s = self.reg(format!("and {} {r}, {}", ty.ir(), ty.width() - 1));
                let val = self.reg(format!("shl {} {l}, {s}", ty.ir()));
                self.value(ty.clone(), val)
            }
            "wrapping_add" | "wrapping_sub" | "wrapping_mul" | "abs_diff" | "saturating_add"
            | "saturating_sub" | "min" | "max" => {
                self.unify(ty, &args[0].0);
                let x = self.read(&base);
                let y = self.read(&args[0]);
                let t = ty.ir();
                let val = if let Some(op) = id.strip_prefix("wrapping_") {
                    self.reg(format!("{op} {t} {x}, {y}"))
                } else if id == "abs_diff" {
                    let a = self.reg(format!("sub {t} {x}, {y}"));
                    let b = self.reg(format!("sub {t} {y}, {x}"));
                    let c = self.reg(format!("icmp uge {t} {x}, {y}"));
                    self.reg(format!("select i1 {c}, {t} {a}, {t} {b}"))
                } else if id == "saturating_add" {
                    let sum = self.reg(format!("add {t} {x}, {y}"));
                    let overflow = self.reg(format!("icmp ult {t} {sum}, {x}"));
                    self.reg(format!("select i1 {overflow}, {t} -1, {t} {sum}"))
                } else if id == "saturating_sub" {
                    let smaller = self.reg(format!("icmp ult {t} {x}, {y}"));
                    let diff = self.reg(format!("sub {t} {x}, {y}"));
                    self.reg(format!("select i1 {smaller}, {t} 0, {t} {diff}"))
                } else {
                    let cmp = if id == "min" { "ult" } else { "ugt" };
                    let c = self.reg(format!("icmp {cmp} {t} {x}, {y}"));
                    self.reg(format!("select i1 {c}, {t} {x}, {t} {y}"))
                };
                self.value(ty.clone(), val)
            }
            "leading_zeros" | "trailing_zeros" => {
                let t = self.actual(ty).ir();
                let x = self.read(&base);
                let op = if id == "leading_zeros" {
                    "ctlz"
                } else {
                    "cttz"
                };
                let val =
                    self.intrinsic(&t, &format!("llvm.{op}.{t}"), &[(&t, &x), ("i1", "false")]);
                let tmp = self.value(ty.clone(), val);
                self.cast(tmp, Int(32))
            }
            "swap_bytes" => {
                let t = ty.ir();
                let x = self.read(&base);
                let r = self.intrinsic(&t, &format!("llvm.bswap.{t}"), &[(&t, &x)]);
                self.value(ty.clone(), r)
            }
            "to_bits" => {
                assert_eq!(ty, &Float);
                V(Int(32), base.1)
            }
            "cast_signed" => V(Signed(ty.width()), base.1),
            "to_be_bytes" | "to_le_bytes" => {
                let w = ty.width();
                let mut x = self.read(&base);
                if id == "to_be_bytes" {
                    let t = ty.ir();
                    x = self.intrinsic(&t, &format!("llvm.bswap.{t}"), &[(&t, &x)])
                }
                let v = self.value(ty.clone(), x);
                V(Array(Box::new(BYTE), w as usize / 8), v.1)
            }
            "cast" if matches!(ty, Simd(16, 8)) => {
                let x = self.read(&base);
                let r = self.reg(format!("zext <8 x i16> {x} to <8 x i32>"));
                self.value(Simd(32, 8), r)
            }
            "cast" if matches!(ty, Simd(16, 32)) => base,
            "to_array" => {
                let Simd(w, n) = ty else {
                    panic!("expected lanes")
                };
                V(Array(Box::new(Int(*w)), *n), base.1)
            }
            "simd_eq" | "simd_lt" => {
                let Simd(_, n) = ty else {
                    panic!("expected lanes")
                };
                self.unify(ty, &args[0].0);
                let x = self.read(&base);
                let y = self.read(&args[0]);
                let op = if id == "simd_eq" { "eq" } else { "slt" };
                let r = self.reg(format!("icmp {op} {} {x}, {y}", ty.ir()));
                let bits = self.reg(format!("bitcast <{n} x i1> {r} to i{n}"));
                self.value(Int(*n as u32), bits)
            }
            "to_bitmask" => self.cast(base, US),
            _ => panic!("unsupported method {ty:?}.{id}"),
        }
    }
}
