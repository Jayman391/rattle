use super::methods::size;
use super::*;
use quote::quote;

impl Gen<'_> {
    pub(super) fn index_num(&mut self, e: &Expr) -> String {
        let v = self.expr(e);
        self.unify(&v.0, &US);
        self.read(&v)
    }
    fn bin(&mut self, b: &syn::ExprBinary) -> V {
        use BinOp::*;
        let l = self.expr(&b.left);
        if matches!(b.op, And(_) | Or(_)) {
            let dest = self.owned(&l);
            let n = self.id();
            let labels = [format!("right{n}"), format!("done{n}")];
            let flag = matches!(b.op, Or(_)) as usize;
            self.branch(&l, &labels[flag], &labels[1 - flag]);
            self.label(&labels[0]);
            let r = self.expr(&b.right);
            self.copy(&dest, &r);
            self.jump(&labels[1]);
            self.label(&labels[1]);
            return dest;
        }
        let r = self.expr(&b.right);
        if matches!(self.actual(&l.0), Slice(_)) && matches!(b.op, Eq(_) | Ne(_)) {
            let (a, p, m) = self.seq(&l);
            let (c, q, n) = self.seq(&r);
            self.unify(&a, &BYTE);
            self.unify(&c, &BYTE);
            let x = self.reg(format!(
                "call i1 @equal_bytes(ptr {p}, i64 {m}, ptr {q}, i64 {n})"
            ));
            let x = if matches!(b.op, Ne(_)) {
                self.reg(format!("xor i1 {x}, true"))
            } else {
                x
            };
            return self.value(BOOL, x);
        }
        let x = self.read(&l);
        let shift = matches!(b.op, Shl(_) | Shr(_) | ShlAssign(_) | ShrAssign(_));
        let ty = self.actual(&l.0);
        let y = if shift {
            if let Simd(w, n) = ty {
                let c = self.cast(r, Int(w));
                let splat = self.splat(c, n);
                self.read(&splat)
            } else {
                let c = self.cast(r, l.0.clone());
                let y = self.read(&c);
                let width = match self.actual(&l.0) {
                    Var(k) => format!("~#{k}~"),
                    t => t.width().to_string(),
                };
                self.reg(format!("urem {} {y}, {width}", l.0.ir()))
            }
        } else {
            self.unify(&l.0, &r.0);
            self.read(&r)
        };
        let signed = matches!(self.actual(&l.0), Signed(_));
        let op = match b.op {
            Add(_) | AddAssign(_) => "add",
            Sub(_) | SubAssign(_) => "sub",
            Mul(_) | MulAssign(_) => "mul",
            Div(_) | DivAssign(_) => "udiv",
            Rem(_) | RemAssign(_) => "urem",
            BitAnd(_) | BitAndAssign(_) => "and",
            BitOr(_) | BitOrAssign(_) => "or",
            BitXor(_) | BitXorAssign(_) => "xor",
            Shl(_) | ShlAssign(_) => "shl",
            Shr(_) | ShrAssign(_) => "lshr",
            Lt(_) if signed => "icmp slt",
            Le(_) if signed => "icmp sle",
            Gt(_) if signed => "icmp sgt",
            Ge(_) if signed => "icmp sge",
            Lt(_) => "icmp ult",
            Le(_) => "icmp ule",
            Gt(_) => "icmp ugt",
            Ge(_) => "icmp uge",
            Eq(_) => "icmp eq",
            Ne(_) => "icmp ne",
            _ => panic!("unsupported operator {:?}", b.op),
        };
        if op == "udiv" || op == "urem" {
            self.guard(format!("icmp ne {} {y}, 0", l.0.ir()))
        }
        let value = self.reg(format!("{op} {} {x}, {y}", l.0.ir()));
        if matches!(
            b.op,
            AddAssign(_)
                | SubAssign(_)
                | MulAssign(_)
                | DivAssign(_)
                | RemAssign(_)
                | BitAndAssign(_)
                | BitOrAssign(_)
                | BitXorAssign(_)
                | ShlAssign(_)
                | ShrAssign(_)
        ) {
            self.put(&l, value);
            V(Unit, String::new())
        } else {
            self.value(if op.starts_with("icmp") { BOOL } else { l.0 }, value)
        }
    }
    fn assign(&mut self, to: &Expr, v: V) {
        if let Expr::Tuple(t) = to {
            for (i, e) in t.elems.iter().enumerate() {
                let f = self.field(&v, i);
                self.assign(e, f)
            }
        } else {
            let d = self.expr(to);
            let v = self.adapt(v, &d.0);
            self.copy(&d, &v)
        }
    }
    fn variant_value(&mut self, ty: Ty, tag: usize, payload: Option<&V>) -> V {
        let r = self.value(ty, "zeroinitializer");
        let d = self.field(&r, 0);
        self.put(&d, tag);
        if let Some(value) = payload {
            let d = self.field(&r, tag);
            self.copy(&d, value)
        }
        r
    }
    fn path_value(&mut self, name: &str) -> V {
        if let Some(v) = self.names.get(name) {
            return v.clone();
        }
        if name == "None" {
            let ty = self.fresh();
            return self.value(Opt(Box::new(ty)), "zeroinitializer");
        }
        if let Some(t) = name.strip_suffix("::MAX") {
            return self.value(primitive(t).unwrap(), "-1");
        }
        let full = self.w.resolve(self.scope, name);
        if let Some((scope, e)) = self.w.records.get(&full) {
            let saved = self.scope;
            self.scope = scope;
            let locals = std::mem::take(&mut self.names);
            let v = self.expr(e);
            self.names = locals;
            self.scope = saved;
            return v;
        }
        if let Some((ty, value)) = self.w.constants.get(&full) {
            return self.value(ty.clone(), value);
        }
        if let Some((ty, _)) = self.w.statics.get(&full) {
            return V(ty.clone(), format!("@{}", symbol(&full)));
        }
        if let Some((ty, i)) = self.w.variants.get(&full) {
            return self.variant_value(Named(ty.clone()), *i, None);
        }
        panic!("unknown binding {name} ({full})")
    }
    fn invoke(&mut self, x: &syn::ExprCall) -> V {
        let Expr::Path(p) = &*x.func else {
            panic!("expected function name")
        };
        let name = path(&p.path);
        let mut args: Vec<_> = x.args.iter().map(|e| self.expr(e)).collect();
        let k = self.w.resolve(self.scope, &name);
        if let Some((ty, i)) = self.w.variants.get(&k) {
            let t = self.tuple(&args);
            return self.variant_value(Named(ty.clone()), *i, Some(&t));
        }
        if let Some((base, m)) = name.split_once("::") {
            if let Some(Simd(w, n)) = primitive(base) {
                return self.simd_new(w, n, m, args.remove(0));
            }
        }
        match name.as_str() {
            "Some" => self.variant_value(Opt(Box::new(args[0].0.clone())), 1, Some(&args[0])),
            "Ok" | "Err" => {
                let other = self.fresh();
                let t = args[0].0.clone();
                let (tag, a, b) = if name == "Ok" {
                    (1, t, other)
                } else {
                    (2, other, t)
                };
                self.variant_value(Res(Box::new(a), Box::new(b)), tag, Some(&args[0]))
            }
            "Vec::new" | "Vec::with_capacity" => {
                let t = self.fresh();
                let v = self.value(Vector(Box::new(t.clone())), "zeroinitializer");
                if !args.is_empty() {
                    let n = self.read(&args[0]);
                    self.unify(&args[0].0, &US);
                    self.reserve(&v, &t, &n);
                }
                v
            }
            "Box::new" => {
                let t = args[0].0.clone();
                let p = self.reg(format!("call ptr @rt_alloc(i64 {})", size(&t)));
                self.copy(&V(t.clone(), p.clone()), &args[0]);
                self.value(Heap(Box::new(t)), p)
            }
            "chunk_at_mut" => {
                let (t, p, n) = self.seq(&args[0]);
                self.unify(&args[1].0, &US);
                let i = self.read(&args[1]);
                self.guard(format!("icmp ule i64 {i}, {n}"));
                let left = self.reg(format!("sub i64 {n}, {i}"));
                let bytes = self.reg(format!("mul i64 {left}, {}", size(&t)));
                let arr = self.fresh();
                self.guard(format!("icmp uge i64 {bytes}, {}", size(&arr)));
                let addr = self.reg(format!("getelementptr {}, ptr {p}, i64 {i}", t.ir()));
                self.value(arr.reference(), addr)
            }
            "replace" => {
                let dest = self.deref(&args[0]);
                let out = self.owned(&dest);
                self.copy(&dest, &args[1]);
                out
            }
            _ if k == "checksum::adler32" => {
                let (_, p, len) = self.seq(&args[0]);
                let x = self.reg(format!("call i32 @kernel_adler32(ptr {p}, i64 {len})"));
                self.value(Int(32), x)
            }
            _ => {
                let f = self
                    .w
                    .funcs
                    .get(&k)
                    .unwrap_or_else(|| panic!("missing function {name} -> {k}"));
                // Inline the inferred Vec<T> constructor. Its element type
                // is fixed by the caller when it uses the resulting vector.
                if matches!(&f.ret,Vector(t) if matches!(&**t,Named(n) if n.ends_with("::T"))) {
                    assert_eq!(args.len(), 1);
                    self.unify(&args[0].0, &f.args[0].1);
                    let old = std::mem::take(&mut self.names);
                    self.names.insert(f.args[0].0.clone(), args.remove(0));
                    let v = self.block(&f.body);
                    self.names = old;
                    return v;
                }
                let param = if let syn::PathArguments::AngleBracketed(a) =
                    &p.path.segments.last().unwrap().arguments
                {
                    let syn::GenericArgument::Const(n) = &a.args[0] else {
                        panic!("const generic expected")
                    };
                    self.w.number(self.scope, n)
                } else {
                    None
                };
                self.call(&k, param, args)
            }
        }
    }
    pub(super) fn expr(&mut self, e: &Expr) -> V {
        match e {
            Expr::Path(p) => self.path_value(&path(&p.path)),
            Expr::Paren(p) => self.expr(&p.expr),
            Expr::Block(b) => self.block(&b.block),
            Expr::Call(x) => self.invoke(x),
            Expr::MethodCall(m) => self.method(m),
            Expr::Lit(x) => match &x.lit {
                syn::Lit::Bool(b) => self.value(BOOL, b.value),
                syn::Lit::Int(n) => {
                    let t = if n.suffix().is_empty() {
                        self.fresh()
                    } else {
                        primitive(n.suffix()).unwrap()
                    };
                    self.value(t, n.base10_digits())
                }
                _ => panic!("unsupported literal"),
            },
            Expr::Binary(x) => self.bin(x),
            Expr::Assign(x) => {
                let v = self.expr(&x.right);
                self.assign(&x.left, v);
                V(Unit, String::new())
            }
            Expr::Cast(c) => {
                let v = self.expr(&c.expr);
                self.cast(v, self.w.ty(self.scope, &c.ty))
            }
            Expr::Reference(r) => {
                let v = self.expr(&r.expr);
                if matches!(r.expr.as_ref(),Expr::Index(x) if matches!(&*x.index,Expr::Range(_)))
                    || matches!(&v.0, Slice(_))
                {
                    v
                } else {
                    self.value(v.0.reference(), v.1)
                }
            }
            Expr::Unary(u) => {
                let v = self.expr(&u.expr);
                match u.op {
                    syn::UnOp::Deref(_) => match self.actual(&v.0) {
                        Ref(t) | Heap(t) => V(*t, self.read(&v)),
                        Vector(_) | Slice(_) => self.sub(&v, "0".into(), None),
                        t => panic!("deref {t:?}"),
                    },
                    syn::UnOp::Not(_) => {
                        let x = self.read(&v);
                        let r = self.reg(format!("xor {} {x}, -1", v.0.ir()));
                        self.value(v.0, r)
                    }
                    _ => panic!("unary {}", quote!(#e)),
                }
            }
            Expr::Field(f) => {
                let base = self.expr(&f.base);
                self.named_field(&base, &member(&f.member))
            }
            Expr::Index(i) => {
                let v = self.expr(&i.expr);
                if let Expr::Range(r) = &*i.index {
                    assert!(matches!(r.limits, syn::RangeLimits::HalfOpen(_)));
                    let start = r
                        .start
                        .as_ref()
                        .map_or_else(|| "0".into(), |x| self.index_num(x));
                    let end = r.end.as_ref().map(|x| self.index_num(x));
                    return self.sub(&v, start, end);
                }
                let (t, p, n) = self.seq(&v);
                let index = self.index_num(&i.index);
                self.guard(format!("icmp ult i64 {index}, {n}"));
                let addr = self.reg(format!("getelementptr {}, ptr {p}, i64 {index}", t.ir()));
                V(t, addr)
            }
            Expr::Tuple(t) => {
                let vs = t.elems.iter().map(|e| self.expr(e)).collect::<Vec<_>>();
                self.tuple(&vs)
            }
            Expr::Struct(s) => {
                let name = self.w.resolve(self.scope, &path(&s.path));
                let ty = Named(name.clone());
                let v = self.slot(ty);
                if let Some(rest) = &s.rest {
                    let x = self.expr(rest);
                    self.copy(&v, &x)
                }
                for field in &s.fields {
                    let d = self.named_field(&v, &member(&field.member));
                    let x = self.expr(&field.expr);
                    let x = self.adapt(x, &d.0);
                    self.copy(&d, &x);
                }
                if let Some((ty, i)) = self.w.variants.get(&name) {
                    self.variant_value(Named(ty.clone()), *i, Some(&v))
                } else {
                    v
                }
            }
            Expr::Repeat(a) => {
                let n = self.w.number(self.scope, &a.len).expect("static length") as usize;
                let x = self.expr(&a.expr);
                let v = self.slot(Array(Box::new(x.0.clone()), n));
                self.fill(&x, &v.1, &n.to_string());
                v
            }
            Expr::Array(a) => {
                let t = self.fresh();
                let v = self.slot(Array(Box::new(t), a.elems.len()));
                for (i, e) in a.elems.iter().enumerate() {
                    let elem = self.expr(e);
                    let d = self.field(&v, i);
                    self.copy(&d, &elem)
                }
                v
            }
            Expr::Macro(m) if m.mac.path.is_ident("vec") => {
                let tokens = &m.mac.tokens;
                let array: Expr = syn::parse_quote!([#tokens]);
                match array {
                    Expr::Repeat(r) => {
                        let x = self.expr(&r.expr);
                        let n = self.index_num(&r.len);
                        let v = self.value(Vector(Box::new(x.0.clone())), "zeroinitializer");
                        self.reserve(&v, &x.0, &n);
                        let len = self.field(&v, 1);
                        self.put(&len, &n);
                        let (_, p, _) = self.seq(&v);
                        self.fill(&x, &p, &n);
                        v
                    }
                    _ => {
                        let a = self.expr(&array);
                        let (t, p, n) = self.seq(&a);
                        let v = self.value(Vector(Box::new(t.clone())), "zeroinitializer");
                        self.append(&v, &t, &p, &n);
                        v
                    }
                }
            }
            Expr::Macro(m) if m.mac.path.is_ident("matches") => {
                let tokens = &m.mac.tokens;
                let (test, pat): (Expr, Expr) = syn::parse2::<syn::ExprTuple>(quote!((#tokens)))
                    .map(|x| (x.elems[0].clone(), x.elems[1].clone()))
                    .unwrap();
                let Expr::Path(p) = pat else {
                    panic!("expected unit pattern")
                };
                let tag = self.w.variants[&self.w.resolve(self.scope, &path(&p.path))].1;
                let v = self.expr(&test);
                let r = self.tag(&v, tag);
                self.value(BOOL, r)
            }
            _ => self.flow(e),
        }
    }
}
