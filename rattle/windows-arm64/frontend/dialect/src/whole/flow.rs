use super::*;
fn unit() -> V {
    V(Unit, String::new())
}
impl Gen<'_> {
    pub(super) fn jump(&mut self, label: &str) {
        self.inst(format!("br label %{label}"))
    }
    pub(super) fn label(&mut self, label: &str) {
        writeln!(self.code, "{label}:").unwrap()
    }
    pub(super) fn branch(&mut self, c: &V, yes: &str, no: &str) {
        self.unify(&c.0, &BOOL);
        let x = self.read(c);
        self.inst(format!("br i1 {x}, label %{yes}, label %{no}"))
    }
    fn dead(&mut self) -> V {
        let n = self.id();
        self.label(&format!("dead{n}"));
        V(Never, String::new())
    }
    pub(super) fn return_value(&mut self, v: V) {
        if v.0 == Never {
            self.inst("unreachable");
            return;
        }
        if self.ret != Unit {
            let ret = self.ret.clone();
            let x = self.adapt(v, &ret);
            self.copy(&V(ret, "%out".into()), &x)
        }
        self.inst("ret void");
    }
    pub(super) fn block(&mut self, b: &syn::Block) -> V {
        let outer = self.names.clone();
        let mut tail = unit();
        for stmt in &b.stmts {
            tail = unit();
            match stmt {
                Stmt::Local(l) => {
                    let Some(init) = &l.init else {
                        let Pat::Ident(i) = &l.pat else {
                            panic!("binding needs initializer")
                        };
                        let ty = self.fresh();
                        let v = self.slot(ty);
                        self.names.insert(i.ident.to_string(), v);
                        continue;
                    };
                    let v = self.expr(&init.expr);
                    if let Some((_, fail)) = &init.diverge {
                        let n = self.id();
                        let ok = format!("let{n}");
                        let bad = format!("fail{n}");
                        let test = self.test(&l.pat, &v);
                        self.branch(&test, &ok, &bad);
                        self.label(&bad);
                        self.expr(fail);
                        self.inst("unreachable");
                        self.label(&ok);
                    }
                    self.bind(&l.pat, &v, false);
                }
                Stmt::Expr(e, semi) => {
                    let v = self.expr(e);
                    if semi.is_none() || v.0 == Never {
                        tail = v
                    }
                }
                _ => panic!("unsupported statement: {}", quote::quote!(#stmt)),
            }
        }
        self.names = outer;
        tail
    }
    fn variant(&self, p: &syn::Path) -> usize {
        match path(p).as_str() {
            "None" => 0,
            "Some" | "Ok" => 1,
            "Err" => 2,
            other => self.w.variants[&self.w.resolve(self.scope, other)].1,
        }
    }
    fn test(&mut self, pat: &Pat, v: &V) -> V {
        let d = self.deref(v);
        let cond = match pat {
            Pat::Wild(_) => return self.value(BOOL, "true"),
            Pat::Ident(i) if i.ident == "None" => self.tag(&d, 0),
            Pat::Path(p) => self.tag(&d, self.variant(&p.path)),
            Pat::Struct(p) => self.tag(&d, self.variant(&p.path)),
            Pat::Tuple(t) => {
                let mut check = "true".into();
                for (i, p) in t.elems.iter().enumerate() {
                    let elem = self.field(&d, i);
                    let c = self.test(p, &elem);
                    let r = self.read(&c);
                    check = self.reg(format!("and i1 {check}, {r}"));
                }
                check
            }
            Pat::Or(o) => {
                let mut check = "false".into();
                for p in &o.cases {
                    let c = self.test(p, &d);
                    let r = self.read(&c);
                    check = self.reg(format!("or i1 {check}, {r}"))
                }
                check
            }
            Pat::TupleStruct(p) => self.tag(&d, self.variant(&p.path)),
            Pat::Range(r) => {
                let x = self.read(&d);
                let mut test = "true".into();
                if let Some(lo) = &r.start {
                    let n = self.w.number(self.scope, lo).unwrap();
                    test = self.reg(format!("icmp uge {} {x}, {n}", d.0.ir()));
                }
                if let Some(hi) = &r.end {
                    let n = self.w.number(self.scope, hi).unwrap();
                    let cmp = if matches!(r.limits, syn::RangeLimits::Closed(_)) {
                        "ule"
                    } else {
                        "ult"
                    };
                    let b = self.reg(format!("icmp {cmp} {} {x}, {n}", d.0.ir()));
                    test = self.reg(format!("and i1 {test}, {b}"));
                }
                test
            }
            Pat::Lit(p) => {
                let n = if let syn::Lit::Bool(b) = &p.lit {
                    b.value as u64
                } else {
                    self.w.number(self.scope, &Expr::Lit(p.clone())).unwrap()
                };
                let x = self.read(&d);
                self.reg(format!("icmp eq {} {x}, {n}", d.0.ir()))
            }
            Pat::Reference(r) if matches!(&*r.pat, Pat::Slice(_)) => {
                let (_, _, len) = self.seq(&d);
                let Pat::Slice(s) = &*r.pat else {
                    unreachable!()
                };
                self.reg(format!("icmp uge i64 {len}, {}", s.elems.len() - 1))
            }
            _ => panic!("pattern test {}", quote::quote!(#pat)),
        };
        self.value(BOOL, cond)
    }
    pub(super) fn tag(&mut self, v: &V, tag: usize) -> String {
        let t = self.field(v, 0);
        let x = self.read(&t);
        self.reg(format!("icmp eq i8 {x}, {tag}"))
    }
    fn bind(&mut self, pat: &Pat, v: &V, by_ref: bool) {
        match pat {
            Pat::Wild(_) | Pat::Or(_) | Pat::Path(_) | Pat::Range(_) | Pat::Lit(_) => {}
            Pat::Ident(p) if p.ident == "None" => {}
            Pat::Ident(p) => {
                let local = if by_ref {
                    self.value(v.0.reference(), &v.1)
                } else {
                    self.owned(v)
                };
                self.names.insert(p.ident.to_string(), local);
            }
            Pat::Type(t) => {
                let want = self.w.ty(self.scope, &t.ty);
                let v = self.adapt(v.clone(), &want);
                self.bind(&t.pat, &v, by_ref)
            }
            Pat::Struct(s) => {
                let by_ref = by_ref || matches!(self.actual(&v.0), Ref(_));
                let value = if let Some((_, i)) = self
                    .w
                    .variants
                    .get(&self.w.resolve(self.scope, &path(&s.path)))
                {
                    self.field(v, *i)
                } else {
                    v.clone()
                };
                for p in &s.fields {
                    let f = self.named_field(&value, &member(&p.member));
                    self.bind(&p.pat, &f, by_ref);
                }
            }
            Pat::Tuple(t) => {
                for (i, p) in t.elems.iter().enumerate() {
                    let val = self.field(v, i);
                    self.bind(p, &val, by_ref)
                }
            }
            Pat::TupleStruct(t) => {
                let is_ref = by_ref || matches!(self.actual(&v.0), Ref(_));
                let base = self.deref(v);
                let payload = self.field(&base, self.variant(&t.path));
                if matches!(base.0, Named(_)) {
                    for (i, p) in t.elems.iter().enumerate() {
                        let f = self.field(&payload, i);
                        self.bind(p, &f, is_ref)
                    }
                } else {
                    self.bind(&t.elems[0], &payload, is_ref)
                }
            }
            Pat::Reference(r) => {
                let Pat::Slice(s) = &*r.pat else {
                    panic!("expected slice pattern")
                };
                let (t, ptr, _) = self.seq(v);
                for (i, p) in s.elems.iter().enumerate() {
                    if let Pat::Ident(id) = p {
                        if let Some((_, rest)) = &id.subpat {
                            assert!(matches!(&**rest, Pat::Rest(_)));
                            let tail = self.sub(v, i.to_string(), None);
                            self.names.insert(id.ident.to_string(), tail);
                            continue;
                        }
                    }
                    let addr = self.reg(format!("getelementptr {}, ptr {ptr}, i64 {i}", t.ir()));
                    self.bind(p, &V(t.clone(), addr), false)
                }
            }
            _ => panic!("binding {}", quote::quote!(#pat)),
        }
    }
    fn merge(&mut self, result: &mut Option<V>, v: V) {
        if v.0 == Never {
            return;
        }
        if v.0 == Unit {
            if let Some(dest) = result {
                assert_eq!(dest.0, Unit)
            }
            *result = Some(unit());
        } else {
            let dest = result.get_or_insert_with(|| self.slot(v.0.clone()));
            self.copy(dest, &v);
        }
    }
    pub(super) fn flow(&mut self, e: &Expr) -> V {
        let n = self.id();
        let (yes, no, end) = (format!("yes{n}"), format!("no{n}"), format!("end{n}"));
        let mut result = None;
        match e {
            Expr::Return(r) => {
                let v = r.expr.as_ref().map_or_else(unit, |x| self.expr(x));
                self.return_value(v);
                return self.dead();
            }
            Expr::Continue(_) | Expr::Break(_) => {
                let (head, end) = self.loops.last().unwrap().clone();
                self.jump(if matches!(e, Expr::Break(_)) {
                    &end
                } else {
                    &head
                });
                return self.dead();
            }
            Expr::Loop(_) | Expr::While(_) => {
                self.jump(&yes);
                self.label(&yes);
                self.loops.push((yes.clone(), end.clone()));
                let body = match e {
                    Expr::While(w) => {
                        let c = self.expr(&w.cond);
                        self.branch(&c, &no, &end);
                        self.label(&no);
                        &w.body
                    }
                    Expr::Loop(l) => &l.body,
                    _ => unreachable!(),
                };
                self.block(body);
                self.jump(&yes);
                self.loops.pop();
                self.label(&end);
                return if matches!(e, Expr::Loop(_)) {
                    V(Never, String::new())
                } else {
                    unit()
                };
            }
            Expr::If(i) => {
                let outer = self.names.clone();
                if let Expr::Let(l) = &*i.cond {
                    let v = self.expr(&l.expr);
                    let c = self.test(&l.pat, &v);
                    self.branch(&c, &yes, &no);
                    self.label(&yes);
                    self.bind(&l.pat, &v, false);
                } else {
                    let c = self.expr(&i.cond);
                    self.branch(&c, &yes, &no);
                    self.label(&yes);
                }
                let y = self.block(&i.then_branch);
                self.merge(&mut result, y);
                self.jump(&end);
                self.names = outer;
                self.label(&no);
                let x = i
                    .else_branch
                    .as_ref()
                    .map_or_else(unit, |(_, x)| self.expr(x));
                self.merge(&mut result, x);
                self.jump(&end);
            }
            Expr::Match(m) => {
                let v = self.expr(&m.expr);
                for (i, arm) in m.arms.iter().enumerate() {
                    let outer = self.names.clone();
                    let test = self.test(&arm.pat, &v);
                    let next = format!("{no}_{i}");
                    let take = format!("{yes}_{i}");
                    self.branch(&test, &take, &next);
                    self.label(&take);
                    self.bind(&arm.pat, &v, false);
                    if let Some((_, cond)) = &arm.guard {
                        let test = self.expr(cond);
                        let label = format!("guard{n}_{i}");
                        self.branch(&test, &label, &next);
                        self.label(&label);
                    }
                    let v = self.expr(&arm.body);
                    self.merge(&mut result, v);
                    self.jump(&end);
                    self.label(&next);
                    self.names = outer;
                }
                self.jump("trap");
            }
            Expr::Try(t) => {
                let v = self.expr(&t.expr);
                let ok = self.tag(&v, 1);
                self.inst(format!("br i1 {ok}, label %{yes}, label %{no}"));
                self.label(&no);
                let fail = self.value(self.ret.clone(), "zeroinitializer");
                if matches!(self.actual(&v.0), Res(..)) {
                    let tag = self.field(&fail, 0);
                    self.put(&tag, "2");
                    let dst = self.field(&fail, 2);
                    let src = self.field(&v, 2);
                    self.copy(&dst, &src);
                }
                self.return_value(fail);
                self.label(&yes);
                return self.field(&v, 1);
            }
            _ => panic!("unsupported expression {}", quote::quote!(#e)),
        }
        self.label(&end);
        result.unwrap_or(V(Never, String::new()))
    }
}
