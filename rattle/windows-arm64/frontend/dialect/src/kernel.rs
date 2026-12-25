//! Emit LLVM IR directly for scalar kernels or a multi-crate codec.
//! Clang lowers the IR to Windows ARM64 COFF objects.
mod syntax;
mod whole;

use std::collections::HashMap;
use std::fmt::Write;
use syn::{BinOp, Block, Expr, FnArg, Item, Lit, Pat, Stmt, Type};

type Result<T> = std::result::Result<T, String>;
macro_rules! reject {
    ($msg:expr) => {
        return Err($msg.into())
    };
}

// Unsuffixed literals can acquire their width from a later assignment.
// Leave width references in the IR until all constraints have been seen.
#[derive(Default)]
struct Widths(Vec<usize>);
impl Widths {
    fn fresh(&mut self) -> Ty {
        let n = self.0.len() + 65;
        self.0.push(n);
        Ty::Int(n)
    }
    fn resolve(&self, mut n: usize) -> usize {
        while n > 64 && self.0[n - 65] != n {
            n = self.0[n - 65];
        }
        n
    }
    fn unify(&mut self, a: &Ty, b: &Ty) -> Result<()> {
        if let (Ty::Int(a), Ty::Int(b)) = (a, b) {
            let (a, b) = (self.resolve(*a), self.resolve(*b));
            if a != b {
                if a.max(b) <= 64 {
                    reject!("incompatible integer widths");
                }
                self.0[a.max(b) - 65] = a.min(b);
            }
        } else if let (Tuple(x), Tuple(y)) = (a, b) {
            if x.len() != y.len() {
                reject!("incompatible tuple sizes");
            }
            for (l, r) in x.iter().zip(y) {
                self.unify(l, r)?;
            }
        } else if a != b {
            return Err(format!("incompatible types {a:?} and {b:?}"));
        }
        Ok(())
    }
    fn finish(&self, ir: &str) -> Result<String> {
        let mut out = String::new();
        for (i, s) in ir.split('~').enumerate() {
            if i % 2 == 0 {
                out.push_str(s);
                continue;
            }
            let n = self.resolve(
                s.trim_start_matches('#')
                    .parse()
                    .map_err(|_| "invalid type placeholder")?,
            );
            if n > 64 {
                reject!("unconstrained integer literal");
            }
            if !s.starts_with('#') {
                out.push('i');
            }
            write!(out, "{n}").unwrap();
        }
        Ok(out)
    }
}

#[derive(Clone, PartialEq, Debug)]
enum Ty {
    Int(usize),
    Slice,
    Tuple(Vec<Ty>),
    Bool,
}
use Ty::*;
impl Ty {
    fn parse(t: &Type) -> Result<Self> {
        match t {
            Type::Path(p) => {
                Self::integer(&p.path.get_ident().ok_or("expected primitive")?.to_string())
            }
            Type::Reference(r)
                if r.mutability.is_none()
                    && matches!(&*r.elem,Type::Slice(s) if matches!(&*s.elem,Type::Path(p) if p.path.is_ident("u8"))) =>
            {
                Ok(Slice)
            }
            Type::Tuple(t) => Ok(Tuple(
                t.elems.iter().map(Self::parse).collect::<Result<_>>()?,
            )),
            _ => Err("unsupported kernel type".into()),
        }
    }
    fn integer(name: &str) -> Result<Self> {
        match name {
            "usize" | "u64" => Ok(Int(64)),
            "u32" => Ok(Int(32)),
            "u16" => Ok(Int(16)),
            "u8" => Ok(Int(8)),
            _ => Err(format!("unsupported integer {name}")),
        }
    }
    fn llvm(&self) -> String {
        match self {
            Int(n) => format!("~{n}~"),
            Bool => "i1".into(),
            Slice => "{ptr,i64}".into(),
            Tuple(ts) => format!(
                "{{{}}}",
                ts.iter().map(Ty::llvm).collect::<Vec<_>>().join(",")
            ),
        }
    }
}

#[derive(Clone)]
struct Value(Ty, String);
impl Value {
    fn typed(&self) -> String {
        format!("{} {}", self.0.llvm(), self.1)
    }
}

#[derive(Default)]
struct Emitter {
    widths: Widths,
    literals: Vec<(usize, u64)>,
    temps: usize,
    entry: String,
    code: String,
    slots: HashMap<String, (Value, bool)>,
    constants: HashMap<String, Value>,
    functions: HashMap<String, (Vec<Ty>, Ty)>,
}
impl Emitter {
    fn id(&mut self) -> usize {
        self.temps += 1;
        self.temps
    }
    fn emit(&mut self, inst: String) -> String {
        let reg = format!("%v{}", self.id());
        writeln!(self.code, "  {reg} = {inst}").unwrap();
        reg
    }
    fn check(&mut self, test: String) {
        let n = self.id();
        let cond = self.emit(test);
        writeln!(
            self.code,
            "  br i1 {cond}, label %ok{n}, label %trap\nok{n}:"
        )
        .unwrap();
    }
    fn pair(&mut self, ty: Ty, fields: Vec<String>) -> Value {
        let mut v = "poison".to_owned();
        for (i, field) in fields.iter().enumerate() {
            v = self.emit(format!("insertvalue {} {v}, {field}, {i}", ty.llvm()));
        }
        Value(ty, v)
    }
    fn bind(&mut self, pat: &Pat, v: Value) -> Result<()> {
        match pat {
            Pat::Ident(p) if p.by_ref.is_none() && p.subpat.is_none() => {
                let name = p.ident.to_string();
                let slot = format!("%s{}", self.id());
                writeln!(self.entry, "  {slot} = alloca {}", v.0.llvm()).unwrap();
                writeln!(self.code, "  store {}, ptr {slot}", v.typed()).unwrap();
                self.slots
                    .insert(name, (Value(v.0, slot), p.mutability.is_some()));
            }
            Pat::Tuple(t) => {
                let Tuple(types) = &v.0 else {
                    reject!("expected tuple");
                };
                if types.len() != t.elems.len() {
                    reject!("wrong tuple length");
                }
                for (i, p) in t.elems.iter().enumerate() {
                    let field = self.emit(format!("extractvalue {}, {i}", v.typed()));
                    self.bind(p, Value(types[i].clone(), field))?;
                }
            }
            Pat::Type(t) => {
                self.widths.unify(&v.0, &Ty::parse(&t.ty)?)?;
                self.bind(&t.pat, v)?;
            }
            _ => reject!("unsupported binding"),
        }
        Ok(())
    }
    fn assign(&mut self, lhs: &Expr, v: Value) -> Result<()> {
        let name = ident(lhs)?;
        let (slot, true) = self.slots.get(&name).ok_or("unknown destination")? else {
            reject!("immutable assignment");
        };
        self.widths.unify(&slot.0, &v.0)?;
        writeln!(self.code, "  store {}, ptr {}", v.typed(), slot.1).unwrap();
        Ok(())
    }
    fn numeric(&mut self, op: &BinOp, l: Value, r: Value) -> Result<Value> {
        use BinOp::*;
        if !matches!(l.0, Int(_)) {
            reject!("expected integer operand");
        }
        self.widths.unify(&l.0, &r.0)?;
        let inst = match op {
            Add(_) | AddAssign(_) => "add",
            Sub(_) | SubAssign(_) => "sub",
            Mul(_) | MulAssign(_) => "mul",
            Div(_) | Rem(_) => {
                self.check(format!("icmp ne {}, 0", r.typed()));
                if matches!(op, Div(_)) {
                    "udiv"
                } else {
                    "urem"
                }
            }
            Shl(_) | Shr(_) => {
                self.check(format!(
                    "icmp ult {}, {}",
                    r.typed(),
                    l.0.llvm().replacen("~", "~#", 1)
                ));
                if matches!(op, Shl(_)) {
                    "shl"
                } else {
                    "lshr"
                }
            }
            Lt(_) => "icmp ult",
            Le(_) => "icmp ule",
            Eq(_) => "icmp eq",
            Ne(_) => "icmp ne",
            BitOr(_) => "or",
            BitAnd(_) => "and",
            BitXor(_) => "xor",
            _ => reject!("unsupported operator"),
        };
        let reg = self.emit(format!("{inst} {}, {}", l.typed(), r.1));
        Ok(Value(
            if inst.starts_with("icmp") { Bool } else { l.0 },
            reg,
        ))
    }
    fn slice(&mut self, e: &Expr) -> Result<(String, String)> {
        let s = self.expr(e)?;
        self.widths.unify(&s.0, &Slice)?;
        Ok((
            self.emit(format!("extractvalue {}, 0", s.typed())),
            self.emit(format!("extractvalue {}, 1", s.typed())),
        ))
    }
    fn expr(&mut self, e: &Expr) -> Result<Value> {
        Ok(match e {
            Expr::Paren(p) => self.expr(&p.expr)?,
            Expr::Lit(x) => {
                let Lit::Int(n) = &x.lit else {
                    reject!("expected integer literal");
                };
                let ty = if n.suffix().is_empty() {
                    self.widths.fresh()
                } else {
                    Ty::integer(n.suffix())?
                };
                let Int(width) = ty else { unreachable!() };
                self.literals.push((
                    width,
                    n.base10_parse()
                        .map_err(|_| "integer literal exceeds u64")?,
                ));
                Value(ty, n.base10_digits().into())
            }
            Expr::Path(_) => {
                let name = ident(e)?;
                if let Some((slot, _)) = self.slots.get(&name) {
                    Value(
                        slot.0.clone(),
                        self.emit(format!("load {}, ptr {}", slot.0.llvm(), slot.1)),
                    )
                } else {
                    self.constants
                        .get(&name)
                        .ok_or_else(|| format!("unknown name {name}"))?
                        .clone()
                }
            }
            Expr::Tuple(t) => {
                let elems = t
                    .elems
                    .iter()
                    .map(|e| self.expr(e))
                    .collect::<Result<Vec<_>>>()?;
                self.pair(
                    Tuple(elems.iter().map(|v| v.0.clone()).collect()),
                    elems.iter().map(Value::typed).collect(),
                )
            }
            Expr::Cast(c) => {
                let v = self.expr(&c.expr)?;
                let dest = Ty::parse(&c.ty)?;
                if !matches!(v.0, Int(_)) || !matches!(dest, Int(_)) {
                    reject!("expected unsigned cast");
                }
                // Use a wider intermediate so both narrowing and widening work
                // before integer inference. LLVM folds the pair into one cast.
                let wide = self.emit(format!("zext {} to i128", v.typed()));
                let reg = self.emit(format!("trunc i128 {wide} to {}", dest.llvm()));
                Value(dest, reg)
            }
            Expr::Binary(x) => {
                let l = self.expr(&x.left)?;
                let r = self.expr(&x.right)?;
                self.numeric(&x.op, l, r)?
            }
            Expr::Unary(u) if matches!(u.op, syn::UnOp::Not(_)) => {
                let v = self.expr(&u.expr)?;
                self.widths.unify(&v.0, &Bool)?;
                Value(Bool, self.emit(format!("xor i1 {}, true", v.1)))
            }
            Expr::MethodCall(m) => match (m.method.to_string().as_str(), m.args.len()) {
                ("len", 0) => Value(Int(64), self.slice(&m.receiver)?.1),
                ("is_empty", 0) => {
                    let len = self.slice(&m.receiver)?.1;
                    Value(Bool, self.emit(format!("icmp eq i64 {len}, 0")))
                }
                ("min", 1) => {
                    let a = self.expr(&m.receiver)?;
                    let b = self.expr(&m.args[0])?;
                    let cond = self.numeric(&syn::parse_quote!(<), a.clone(), b.clone())?;
                    let reg = self.emit(format!(
                        "select {}, {}, {}",
                        cond.typed(),
                        a.typed(),
                        b.typed()
                    ));
                    Value(a.0, reg)
                }
                _ => reject!("unsupported method"),
            },
            Expr::Index(x) => self.index(x, false)?,
            Expr::Reference(r) if r.mutability.is_none() => {
                let Expr::Index(x) = &*r.expr else {
                    reject!("expected subslice");
                };
                self.index(x, true)?
            }
            Expr::Call(c) => {
                let name = ident(&c.func)?;
                let (params, ret) = self.functions.get(&name).ok_or("unknown function")?.clone();
                if c.args.len() != params.len() {
                    reject!("wrong argument count");
                }
                let mut args = vec![];
                for (e, t) in c.args.iter().zip(params) {
                    let v = self.expr(e)?;
                    self.widths.unify(&v.0, &t)?;
                    args.push(v.typed());
                }
                let call = self.emit(format!(
                    "call {} @rt_{name}({})",
                    ret.llvm(),
                    args.join(",")
                ));
                Value(ret, call)
            }
            _ => {
                return Err(format!(
                    "unsupported kernel expression: {}",
                    quote::quote!(#e)
                ))
            }
        })
    }
    fn index(&mut self, x: &syn::ExprIndex, tail: bool) -> Result<Value> {
        let (ptr, len) = self.slice(&x.expr)?;
        let idx = if tail {
            let Expr::Range(syn::ExprRange {
                start: Some(start),
                end: None,
                limits: syn::RangeLimits::HalfOpen(_),
                ..
            }) = &*x.index
            else {
                reject!("expected start..");
            };
            self.expr(start)?
        } else {
            self.expr(&x.index)?
        };
        self.widths.unify(&idx.0, &Int(64))?;
        let i = idx.1;
        self.check(format!(
            "icmp {} i64 {i}, {len}",
            if tail { "ule" } else { "ult" }
        ));
        let p = self.emit(format!("getelementptr i8, ptr {ptr}, i64 {i}"));
        Ok(if tail {
            let n = self.emit(format!("sub i64 {len}, {i}"));
            self.pair(Slice, vec![format!("ptr {p}"), format!("i64 {n}")])
        } else {
            Value(Int(8), self.emit(format!("load i8, ptr {p}")))
        })
    }
    fn block(&mut self, b: &Block) -> Result<Option<Value>> {
        let outer = self.slots.clone();
        let mut result = None;
        for stmt in &b.stmts {
            match stmt {
                Stmt::Local(l) => {
                    let init = l.init.as_ref().ok_or("expected initializer")?;
                    if init.diverge.is_some() {
                        reject!("unsupported let-else");
                    }
                    let v = self.expr(&init.expr)?;
                    self.bind(&l.pat, v)?;
                }
                Stmt::Expr(Expr::While(w), _) => {
                    let n = self.id();
                    writeln!(self.code, "  br label %head{n}\nhead{n}:").unwrap();
                    let cond = self.expr(&w.cond)?;
                    self.widths.unify(&cond.0, &Bool)?;
                    writeln!(
                        self.code,
                        "  br {}, label %body{n}, label %end{n}\nbody{n}:",
                        cond.typed()
                    )
                    .unwrap();
                    if self.block(&w.body)?.is_some() {
                        reject!("expected unit loop body");
                    }
                    writeln!(self.code, "  br label %head{n}\nend{n}:").unwrap();
                }
                Stmt::Expr(Expr::Assign(x), _) => {
                    let v = self.expr(&x.right)?;
                    self.assign(&x.left, v)?;
                }
                Stmt::Expr(Expr::Binary(x), Some(_))
                    if matches!(
                        x.op,
                        BinOp::AddAssign(_) | BinOp::SubAssign(_) | BinOp::MulAssign(_)
                    ) =>
                {
                    let l = self.expr(&x.left)?;
                    let r = self.expr(&x.right)?;
                    let v = self.numeric(&x.op, l, r)?;
                    self.assign(&x.left, v)?;
                }
                Stmt::Expr(e, None) => result = Some(self.expr(e)?),
                _ => reject!("unsupported kernel statement"),
            }
        }
        self.slots = outer;
        Ok(result)
    }
    fn compile(mut self, items: &[Item]) -> Result<String> {
        let mut ir =
            "target triple = \"aarch64-w64-windows-gnu\"\ndeclare void @llvm.trap()\n".to_string();
        for item in items {
            match item {
                Item::Const(c) if matches!(*c.expr, Expr::Lit(_)) => {
                    let v = self.expr(&c.expr)?;
                    self.widths.unify(&v.0, &Ty::parse(&c.ty)?)?;
                    self.constants.insert(c.ident.to_string(), v);
                }
                Item::Fn(f) => {
                    if f.sig.unsafety.is_some()
                        || f.sig.asyncness.is_some()
                        || f.sig.abi.is_some()
                        || !f.sig.generics.params.is_empty()
                        || f.sig.variadic.is_some()
                    {
                        reject!("unsupported kernel function qualifiers");
                    }
                    let mut params = vec![];
                    for arg in &f.sig.inputs {
                        let FnArg::Typed(a) = arg else {
                            reject!("methods unsupported");
                        };
                        params.push(Ty::parse(&a.ty)?);
                    }
                    let syn::ReturnType::Type(_, ty) = &f.sig.output else {
                        reject!("expected return type");
                    };
                    self.functions
                        .insert(f.sig.ident.to_string(), (params, Ty::parse(ty)?));
                }
                _ => reject!("expected constant or function"),
            }
        }
        for item in items {
            let Item::Fn(f) = item else { continue };
            let name = f.sig.ident.to_string();
            let (params, ret) = self.functions[&name].clone();
            let mut args = vec![];
            self.slots.clear();
            self.entry.clear();
            self.code.clear();
            for (i, (arg, t)) in f.sig.inputs.iter().zip(params).enumerate() {
                let FnArg::Typed(a) = arg else { unreachable!() };
                args.push(format!("{} %arg{i}", t.llvm()));
                self.bind(&a.pat, Value(t, format!("%arg{i}")))?;
            }
            let v = self.block(&f.block)?.ok_or("expected tail value")?;
            self.widths.unify(&v.0, &ret)?;
            writeln!(ir,"define internal {} @rt_{name}({}) {{\nentry:\n{}{}  ret {}\ntrap:\n  call void @llvm.trap()\n  unreachable\n}}",
                ret.llvm(),args.join(","),self.entry,self.code,v.typed()).unwrap();
            if matches!(f.vis, syn::Visibility::Public(_)) {
                if self.functions[&name].0 != [Slice] || ret != Int(32) {
                    reject!("expected exported fn(&[u8]) -> u32");
                }
                writeln!(
                    ir,
                    "define i32 @kernel_{name}(ptr %base, i64 %len) {{
  %p = insertvalue {{ptr,i64}} poison, ptr %base, 0
  %s = insertvalue {{ptr,i64}} %p, i64 %len, 1
  %r = call i32 @rt_{name}({{ptr,i64}} %s)
  ret i32 %r
}}"
                )
                .unwrap();
            }
        }
        for (var, n) in self.literals {
            let width = self.widths.resolve(var);
            if width > 64 {
                reject!("unconstrained integer literal");
            }
            if width < 64 && n >= 1u64 << width {
                reject!("integer literal does not fit its inferred type");
            }
        }
        self.widths.finish(&ir)
    }
}

fn ident(e: &Expr) -> Result<String> {
    if let Expr::Path(p) = e {
        if let Some(id) = p.path.get_ident() {
            return Ok(id.to_string());
        }
    }
    Err("expected simple name".into())
}

fn main() -> Result<()> {
    let args: Vec<_> = std::env::args_os().collect();
    if args.len() == 5 && args[1] == "codec" {
        let variant = args[3].to_str().ok_or("expected a variant name")?;
        if !matches!(variant, "faster" | "lean_zip") {
            reject!("expected faster or lean_zip");
        }
        let ir = whole::build(std::path::Path::new(&args[2]), variant);
        return std::fs::write(&args[4], ir).map_err(|e| e.to_string());
    }
    if args.len() != 3 {
        reject!("usage: rt-kernel FILE.rt OUTPUT.ll | rt-kernel codec ZLIB_ROOT {faster|lean_zip} OUTPUT.ll");
    }
    let src = std::fs::read_to_string(&args[1]).map_err(|e| e.to_string())?;
    let file = syn::parse_file(&syntax::executable(&src)?).map_err(|e| e.to_string())?;
    let ir = Emitter::default().compile(&file.items)?;
    std::fs::write(&args[2], ir).map_err(|e| e.to_string())
}

#[cfg(test)]
mod tests {
    use super::*;
    fn compile(src: &str) -> Result<String> {
        let file = syn::parse_file(&syntax::executable(src)?).unwrap();
        Emitter::default().compile(&file.items)
    }
    #[test]
    fn original_checksum_has_guarded_reads_and_no_unresolved_types() {
        let ir = compile(include_str!(
            "../../../../third_party/adler2/checksum/src/lib.rt"
        ))
        .unwrap();
        assert!(ir.contains("define i32 @kernel_adler32"));
        assert!(ir.contains("icmp ult i64"));
        assert!(ir.contains("call void @llvm.trap()"));
        assert!(!ir.contains('~'));
    }
    #[test]
    fn infer_mutable_width_and_shadowing() {
        let ir = compile(
            "pub fn f(s:&[u8])->u32 {
            let mut x=0; x+=s[0] as u16;
            let (x,y)=(x as u32,1); x+y
        }",
        )
        .unwrap();
        assert!(ir.contains("add i16"));
        assert!(ir.contains("add i32"));
    }
    #[test]
    fn reject_invalid_kernel_inputs() {
        for src in [
            "pub fn f(a:u32)->u32 { a }",
            "pub fn f(s:&[u8])->u32 { s[0] + 1u32 }",
            "pub fn f(s:&[u8])->u32 { let x = 1; x += 2; x }",
            "pub fn f(s:&[u8])->u32 { 256u8 as u32 }",
            "pub fn f(s:&[u8])->u32 { 1u32 / 4u64 }",
        ] {
            assert!(compile(src).is_err(), "{src}");
        }
    }
}
