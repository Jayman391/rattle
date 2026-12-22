//! Whole-program lowering to LLVM for the executable codec dialect.
//! Each local is an address. LLVM promotes scalar slots to SSA, while
//! borrows remain ordinary pointers and slices carry an explicit length.
use super::syntax;
use std::{
    collections::{BTreeSet, HashMap},
    fmt::Write,
    path::Path,
};
use syn::{BinOp, Expr, Pat, Stmt};
mod world;
use world::{Ty::*, *};
mod expr;
mod flow;
mod methods;

/// A place in the current stack frame, an argument or a static.
#[derive(Clone, Debug)]
struct V(Ty, String);
type Job = (String, Option<u64>);
fn callee(job: &Job) -> String {
    let mut name = symbol(&job.0);
    if let Some(n) = job.1 {
        write!(name, ".{n}").unwrap();
    }
    name
}
struct Gen<'a> {
    w: &'a World,
    scope: &'a str,
    ret: Ty,
    vars: Vec<Option<Ty>>,
    names: HashMap<String, V>,
    loops: Vec<(String, String)>,
    entry: String,
    code: String,
    next: usize,
    work: &'a mut Vec<Job>,
    declarations: &'a mut BTreeSet<String>,
}
impl Gen<'_> {
    fn fresh(&mut self) -> Ty {
        let id = self.vars.len();
        self.vars.push(None);
        Var(id)
    }
    fn actual(&self, t: &Ty) -> Ty {
        if let Var(i) = t {
            if let Some(v) = &self.vars[*i] {
                return self.actual(v);
            }
        }
        t.clone()
    }
    fn unify(&mut self, l: &Ty, r: &Ty) {
        let (a, b) = (self.actual(l), self.actual(r));
        if a == b {
            return;
        }
        match (&a, &b) {
            (Never, _) | (_, Never) => {}
            (Var(i), t) | (t, Var(i)) => self.vars[*i] = Some(t.clone()),
            (Tuple(x), Tuple(y)) if x.len() == y.len() => {
                for (i, j) in x.iter().zip(y) {
                    self.unify(i, j)
                }
            }
            (Ref(x), Ref(y))
            | (Vector(x), Vector(y))
            | (Slice(x), Slice(y))
            | (Opt(x), Opt(y))
            | (Heap(x), Heap(y)) => self.unify(x, y),
            (Array(x, n), Array(y, m)) if n == m => self.unify(x, y),
            (Res(x, y), Res(i, j)) => {
                self.unify(x, i);
                self.unify(y, j)
            }
            _ => panic!("cannot unify {a:?} with {b:?}"),
        }
    }
    // A numeric literal or an empty container can acquire its element type
    // later in the function. Resolve ~id~ to a type and ~#id~ to a shift
    // width only after all constraints have been recorded.
    fn finish(&self, ir: &str) -> String {
        let mut result = String::new();
        for (i, t) in ir.split('~').enumerate() {
            if i % 2 == 0 {
                result.push_str(t);
                continue;
            }
            let ty = self.actual(&Var(t.trim_start_matches('#').parse().unwrap()));
            let ty = if matches!(ty, Var(_)) { Int(32) } else { ty };
            if t.starts_with('#') {
                write!(result, "{}", ty.width()).unwrap()
            } else {
                result.push_str(&self.finish(&ty.ir()))
            }
        }
        result
    }
    fn id(&mut self) -> usize {
        self.next += 1;
        self.next
    }
    fn reg(&mut self, x: impl std::fmt::Display) -> String {
        let r = format!("%v{}", self.id());
        writeln!(self.code, "  {r} = {x}").unwrap();
        r
    }
    fn inst(&mut self, x: impl std::fmt::Display) {
        writeln!(self.code, "  {x}").unwrap()
    }
    fn guard(&mut self, test: String) {
        let ok = self.reg(test);
        let n = self.id();
        self.inst(format!("br i1 {ok}, label %ok{n}, label %trap\nok{n}:"));
    }
    fn slot(&mut self, t: Ty) -> V {
        let p = format!("%s{}", self.id());
        writeln!(self.entry, "  {p} = alloca {}, align 16", t.ir()).unwrap();
        V(t, p)
    }
    fn put(&mut self, v: &V, x: impl std::fmt::Display) {
        self.inst(format!("store {} {x}, ptr {}, align 1", v.0.ir(), v.1))
    }
    fn value(&mut self, t: Ty, x: impl std::fmt::Display) -> V {
        let v = self.slot(t);
        self.put(&v, x);
        v
    }
    fn read(&mut self, v: &V) -> String {
        self.reg(format!("load {}, ptr {}, align 1", v.0.ir(), v.1))
    }
    fn copy(&mut self, d: &V, v: &V) {
        if v.0 == Never {
            return;
        }
        self.unify(&d.0, &v.0);
        if matches!(
            self.actual(&d.0),
            Array(..) | Tuple(_) | Named(_) | Res(..) | Opt(_)
        ) {
            self.inst(format!(
                "call void @llvm.memmove.p0.p0.i64(ptr {}, ptr {}, i64 {}, i1 false)",
                d.1,
                v.1,
                methods::size(&d.0)
            ));
        } else {
            let x = self.read(v);
            self.put(d, x);
        }
    }
    fn owned(&mut self, v: &V) -> V {
        let out = self.slot(v.0.clone());
        self.copy(&out, v);
        out
    }
    fn cast(&mut self, v: V, t: Ty) -> V {
        let x = self.read(&v);
        let from = self.actual(&v.0);
        let r = if t == Float {
            self.reg(format!("sitofp {} {x} to float", from.ir()))
        } else {
            let op = if matches!(from, Signed(_)) {
                "sext"
            } else {
                "zext"
            };
            let w = self.reg(format!("{op} {} {x} to i128", v.0.ir()));
            self.reg(format!("trunc i128 {w} to {}", t.ir()))
        };
        self.value(t, r)
    }
    fn field(&mut self, base: &V, i: usize) -> V {
        let ty = match self.actual(&base.0) {
            Named(n) => self.w.fields[&n][i].1.clone(),
            Tuple(ts) => ts[i].clone(),
            Opt(t) => {
                if i == 0 {
                    BYTE
                } else {
                    *t
                }
            }
            Res(t, e) => match i {
                0 => BYTE,
                1 => *t,
                _ => *e,
            },
            Vector(t) | Slice(t) => {
                if i == 0 {
                    Ref(t)
                } else {
                    US
                }
            }
            Array(t, _) => *t,
            t => panic!("field {i} on {t:?}"),
        };
        V(
            ty,
            self.reg(format!(
                "getelementptr {}, ptr {}, i32 0, i32 {i}",
                base.0.ir(),
                base.1
            )),
        )
    }
    fn named_field(&mut self, v: &V, name: &str) -> V {
        let v = self.deref(v);
        let n = match self.actual(&v.0) {
            Named(t) => self.w.fields[&t]
                .iter()
                .position(|(id, _)| id == name)
                .unwrap_or_else(|| panic!("{t}.{name}")),
            _ => name.parse().unwrap(),
        };
        self.field(&v, n)
    }
    fn deref(&mut self, v: &V) -> V {
        let mut x = v.clone();
        while let Ref(t) | Heap(t) = self.actual(&x.0) {
            x = V(*t, self.read(&x));
        }
        x.0 = self.actual(&x.0);
        x
    }
    fn seq(&mut self, v: &V) -> (Ty, String, String) {
        let v = self.deref(v);
        match &v.0 {
            Array(t, n) => ((**t).clone(), v.1, n.to_string()),
            Vector(t) | Slice(t) => {
                let p = self.field(&v, 0);
                let n = self.field(&v, 1);
                ((**t).clone(), self.read(&p), self.read(&n))
            }
            t => panic!("expected sequence, got {t:?}"),
        }
    }
    fn span(&mut self, el: Ty, p: String, n: String) -> V {
        let s = self.slot(el.slice());
        self.inst(format!("store ptr {p}, ptr {}", s.1));
        let len = self.field(&s, 1);
        self.put(&len, n);
        s
    }
    fn sub(&mut self, v: &V, start: String, end: Option<String>) -> V {
        let (t, p, n) = self.seq(v);
        let b = end.unwrap_or_else(|| n.clone());
        self.guard(format!("icmp ule i64 {b}, {n}"));
        self.guard(format!("icmp ule i64 {start}, {b}"));
        let addr = self.reg(format!("getelementptr {}, ptr {p}, i64 {start}", t.ir()));
        let len = self.reg(format!("sub i64 {b}, {start}"));
        self.span(t, addr, len)
    }
    fn adapt(&mut self, v: V, want: &Ty) -> V {
        let have = self.actual(&v.0);
        match (self.actual(want), &have) {
            (Slice(_), Ref(_) | Array(..) | Vector(_)) => {
                let (t, p, n) = self.seq(&v);
                let s = self.span(t, p, n);
                self.unify(want, &s.0);
                s
            }
            (Ref(t), _) if !matches!(self.actual(&t), Ref(_)) => {
                let d = self.deref(&v);
                self.unify(&t, &d.0);
                self.value(want.clone(), d.1)
            }
            _ => {
                self.unify(&have, want);
                v
            }
        }
    }
    fn tuple(&mut self, values: &[V]) -> V {
        let v = self.slot(Tuple(values.iter().map(|x| x.0.clone()).collect()));
        for (i, x) in values.iter().enumerate() {
            let f = self.field(&v, i);
            self.copy(&f, x)
        }
        v
    }
    fn call(&mut self, name: &str, param: Option<u64>, args: Vec<V>) -> V {
        let f = self
            .w
            .funcs
            .get(name)
            .unwrap_or_else(|| panic!("unknown function {name}"));
        assert_eq!(f.args.len(), args.len(), "argument count for {name}");
        let mut ps = Vec::new();
        let r = self.slot(f.ret.clone());
        ps.push(format!("ptr {}", r.1));
        for (x, (_, ty)) in args.into_iter().zip(&f.args) {
            let v = self.adapt(x, ty);
            let arg = self.owned(&v);
            ps.push(format!("ptr {}", arg.1));
        }
        let job = (name.into(), param);
        self.inst(format!("call void @{}({})", callee(&job), ps.join(",")));
        self.work.push(job);
        r
    }
    fn intrinsic(&mut self, ret: &str, name: &str, args: &[(&str, &str)]) -> String {
        let types = args.iter().map(|(t, _)| *t).collect::<Vec<_>>().join(",");
        let params = args
            .iter()
            .map(|(t, x)| format!("{t} {x}"))
            .collect::<Vec<_>>()
            .join(",");
        self.declarations
            .insert(format!("declare {ret} @{name}({types})"));
        self.reg(format!("call {ret} @{name}({params})"))
    }
    fn translate(&mut self, job: &Job) -> String {
        let f = &self.w.funcs[&job.0];
        let mut args = vec!["ptr %out".to_string()];
        for (i, (id, t)) in f.args.iter().enumerate() {
            args.push(format!("ptr %arg{i}"));
            self.names
                .insert(id.clone(), V(t.clone(), format!("%arg{i}")));
        }
        if let Some(id) = &f.param {
            let n = self.value(US, job.1.unwrap());
            self.names.insert(id.clone(), n);
        }
        let tail = self.block(&f.body);
        self.return_value(tail);
        self.finish(&format!("define internal void @{}({}) {{\nentry:\n{}{}trap:\n  call void @llvm.trap()\n  unreachable\n}}\n",callee(job),args.join(","),self.entry,self.code))
    }
}
// The C wrappers in abi.ll pass opaque pointers, so LLVM cannot check
// that the slots have the layouts expected by the compiled Rattle functions.
fn check_abi(w: &World) {
    let check = |name: &str, params: &[Ty], ret: Ty| {
        let f = &w.funcs[name];
        let args: Vec<_> = f.args.iter().map(|(_, ty)| ty.clone()).collect();
        assert_eq!(args, params, "incompatible arguments to {name}");
        assert_eq!(f.ret, ret, "incompatible result of {name}");
    };
    let bytes = BYTE.slice();
    let result = |t| Res(Box::new(t), Box::new(Named("common::Error".into())));
    check("zip::compress_bound", &[US], US);
    for name in ["codec::deflate", "zip::compress"] {
        check(name, &[bytes.clone(), BYTE, bytes.clone()], US);
    }
    let input_output = [bytes.clone(), bytes];
    check("codec::inflate", &input_output, result(Tuple(vec![US, US])));
    check("zip::decompress", &input_output, result(US));
    let fields = &w.fields["common::Error"];
    assert_eq!(fields.len(), 3);
    for (index, name) in [(1, "Invalid"), (2, "TooSmall")] {
        assert_eq!(
            fields[index],
            (name.into(), Tuple(vec![])),
            "unexpected error layout"
        );
    }
}

pub fn build(root: &Path, variant: &str) -> String {
    let w = World::load(root, variant);
    check_abi(&w);
    let (target, abi) = include_str!("abi.ll").split_once('\n').unwrap();
    let mut ir = format!("{target}\n");
    for (n, fields) in &w.fields {
        writeln!(
            ir,
            "%{} = type {{{}}}",
            symbol(n),
            fields
                .iter()
                .map(|(_, t)| t.ir())
                .collect::<Vec<_>>()
                .join(",")
        )
        .unwrap();
    }
    for (n, (t, init)) in &w.statics {
        writeln!(ir, "@{} = internal constant {} {init}", symbol(n), t.ir()).unwrap();
    }
    ir.push_str(&abi.replace("VARIANT", variant));
    ir.push('\n');
    let mut jobs: Vec<Job> = [
        "codec::deflate",
        "codec::inflate",
        "zip::compress",
        "zip::decompress",
        "zip::compress_bound",
    ]
    .map(|s| (s.into(), None))
    .into();
    let mut done = BTreeSet::new();
    let mut declarations = BTreeSet::new();
    while let Some(job) = jobs.pop() {
        if !done.insert(job.clone()) {
            continue;
        }
        let f = &w.funcs[&job.0];
        let mut g = Gen {
            w: &w,
            scope: &f.scope,
            ret: f.ret.clone(),
            vars: vec![],
            names: HashMap::new(),
            loops: vec![],
            entry: String::new(),
            code: String::new(),
            next: 0,
            work: &mut jobs,
            declarations: &mut declarations,
        };
        let result = std::panic::catch_unwind(std::panic::AssertUnwindSafe(|| g.translate(&job)));
        ir.push_str(&result.unwrap_or_else(|_| panic!("lowering {}", job.0)));
    }
    for d in declarations {
        writeln!(ir, "{d}").unwrap()
    }
    eprintln!("{variant}: {} functions compiled to LLVM IR", done.len());
    ir
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn both_codec_graphs_are_closed() {
        let root = Path::new(env!("CARGO_MANIFEST_DIR")).join("../../../examples/zlib");
        for (variant, prefix) in [("faster", ""), ("lean_zip", "lean_")] {
            let ir = build(&root, variant);
            assert!(!ir.contains('~'), "unresolved type in {variant}");
            assert!(ir.contains(&format!("define i64 @{variant}_encode(")));
            assert!(ir.contains(&format!("define i64 @{variant}_decode(")));
            for name in ["deflate", "inflate"] {
                assert!(ir.contains(&format!("define internal void @rt_{prefix}{name}.{name}(")));
            }
            // Negative gains must not win when joining DEFLATE blocks.
            if variant == "faster" {
                let plan = ir
                    .split("define internal void @rt_blocks.cuts.Marks.plan(")
                    .nth(1)
                    .unwrap()
                    .split("\n}")
                    .next()
                    .unwrap();
                assert!(plan.contains("icmp sge i64"));
            }
            let mut funcs = BTreeSet::new();
            for line in ir
                .lines()
                .filter(|l| l.starts_with("define ") || l.starts_with("declare "))
            {
                let name = line.split_once('@').unwrap().1.split('(').next().unwrap();
                assert!(funcs.insert(name), "duplicate function {name}");
            }
            for line in ir
                .lines()
                .filter(|l| l.contains("call ") && l.contains('@'))
            {
                let name = line.split_once('@').unwrap().1.split('(').next().unwrap();
                assert!(funcs.contains(name), "unresolved call to {name}");
            }
        }
    }
}
