//! Collect crate-local declarations before lowering any bodies. Paths in
//! the symbol table include the crate, module and (for methods) receiver.
use super::*;
use std::collections::BTreeMap;

#[derive(Clone, Debug, PartialEq, Eq)]
pub enum Ty {
    Int(u32),
    Signed(u32),
    Float,
    Unit,
    Never,
    Var(usize),
    Named(String),
    Tuple(Vec<Ty>),
    Array(Box<Ty>, usize),
    Ref(Box<Ty>),
    Slice(Box<Ty>),
    Vector(Box<Ty>),
    Heap(Box<Ty>),
    Opt(Box<Ty>),
    Res(Box<Ty>, Box<Ty>),
    Simd(u32, usize),
}
pub const US: Ty = Int(64);
pub const BYTE: Ty = Int(8);
pub const BOOL: Ty = Int(1);

impl Ty {
    pub fn reference(&self) -> Ty {
        Ref(Box::new(self.clone()))
    }
    pub fn slice(&self) -> Ty {
        Slice(Box::new(self.clone()))
    }
    pub fn ir(&self) -> String {
        match self {
            Int(w) | Signed(w) => format!("i{w}"),
            Float => "float".into(),
            Unit | Never => "{}".into(),
            Named(n) => format!("%{}", symbol(n)),
            Tuple(ts) => format!(
                "{{{}}}",
                ts.iter().map(Ty::ir).collect::<Vec<_>>().join(",")
            ),
            Ref(_) | Heap(_) => "ptr".into(),
            Slice(_) => "{ptr,i64}".into(),
            Vector(_) => "{ptr,i64,i64}".into(),
            Array(t, n) => format!("[{n} x {}]", t.ir()),
            Simd(w, n) => format!("<{n} x i{w}>"),
            Opt(t) => format!("{{i8,{}}}", t.ir()),
            Res(t, e) => format!("{{i8,{},{}}}", t.ir(), e.ir()),
            Var(n) => format!("~{n}~"),
        }
    }
    pub fn width(&self) -> u32 {
        match self {
            Int(w) | Signed(w) | Simd(w, _) => *w,
            _ => panic!("expected integer, got {self:?}"),
        }
    }
}
pub fn symbol(s: &str) -> String {
    format!("rt_{}", s.replace("::", "."))
}
pub fn primitive(s: &str) -> Option<Ty> {
    Some(match s {
        "u8" => BYTE,
        "u16" => Int(16),
        "u32" => Int(32),
        "u64" | "usize" => US,
        "i16" => Signed(16),
        "i32" => Signed(32),
        "i64" => Signed(64),
        "f32" => Float,
        "bool" => BOOL,
        "u8x16" => Simd(8, 16),
        "u8x32" => Simd(8, 32),
        "u16x8" => Simd(16, 8),
        "u32x8" => Simd(32, 8),
        "u64x4" => Simd(64, 4),
        "u16x32" | "i16x32" => Simd(16, 32),
        _ => return None,
    })
}
pub fn path(p: &syn::Path) -> String {
    p.segments
        .iter()
        .map(|x| x.ident.to_string())
        .collect::<Vec<_>>()
        .join("::")
}
pub fn member(m: &syn::Member) -> String {
    match m {
        syn::Member::Named(x) => x.to_string(),
        syn::Member::Unnamed(x) => x.index.to_string(),
    }
}
pub struct Function {
    pub scope: String,
    pub args: Vec<(String, Ty)>,
    pub ret: Ty,
    pub body: syn::Block,
    pub param: Option<String>,
}
#[derive(Default)]
pub struct World {
    pub funcs: BTreeMap<String, Function>,
    pub fields: BTreeMap<String, Vec<(String, Ty)>>,
    pub variants: BTreeMap<String, (String, usize)>,
    pub records: BTreeMap<String, (String, Expr)>,
    pub constants: BTreeMap<String, (Ty, u64)>,
    pub statics: BTreeMap<String, (Ty, String)>,
    pub aliases: BTreeMap<String, Ty>,
    crates: BTreeSet<&'static str>,
    uses: BTreeMap<String, String>,
    modules: Vec<(String, Vec<syn::Item>)>,
}
impl World {
    fn import(&mut self, scope: &str, prefix: &str, u: &syn::UseTree) {
        use syn::UseTree::*;
        match u {
            Name(n) => {
                let name = n.ident.to_string();
                let full = format!("{prefix}{name}");
                let dest = if let Some(rest) = full.strip_prefix("crate::") {
                    format!("{}::{rest}", scope.split("::").next().unwrap())
                } else if self.crates.contains(full.split("::").next().unwrap()) {
                    full
                } else {
                    format!("{scope}::{full}")
                };
                self.uses.insert(format!("{scope}::{name}"), dest);
            }
            Path(p) => self.import(scope, &format!("{prefix}{}::", p.ident), &p.tree),
            Group(g) => {
                for child in &g.items {
                    self.import(scope, prefix, child)
                }
            }
            Glob(_) if prefix == "core::simd::prelude::" => {}
            _ => panic!("unsupported import {u:?}"),
        }
    }
    fn read(&mut self, scope: &str, file: &Path, dir: &Path) {
        let s = std::fs::read_to_string(file).unwrap_or_else(|e| panic!("{}: {e}", file.display()));
        let body = syntax::executable(&s).unwrap_or_else(|e| panic!("{}: {e}", file.display()));
        let items = syn::parse_file(&body)
            .unwrap_or_else(|e| panic!("{}: {e}", file.display()))
            .items;
        for i in &items {
            match i {
                syn::Item::Mod(m) => self.read(
                    &format!("{scope}::{}", m.ident),
                    &dir.join(format!("{}.rt", m.ident)),
                    &dir.join(m.ident.to_string()),
                ),
                syn::Item::Use(u) => self.import(scope, "", &u.tree),
                _ => {}
            }
        }
        self.modules.push((scope.into(), items));
    }
    pub fn resolve(&self, s: &str, p: &str) -> String {
        let mut parts = p.split("::");
        let first = parts.next().unwrap();
        let mut full = if first == "crate" {
            s.split("::").next().unwrap().into()
        } else if first == "self" {
            s.into()
        } else if p.contains("::") && self.crates.contains(first) {
            first.into()
        } else {
            format!("{s}::{first}")
        };
        for part in parts.chain(std::iter::once("")) {
            for _ in 0..8 {
                let Some(next) = self.uses.get(&full) else {
                    break;
                };
                full = next.clone();
            }
            if !part.is_empty() {
                full.push_str("::");
                full.push_str(part);
            }
        }
        full
    }
    pub fn number(&self, s: &str, e: &Expr) -> Option<u64> {
        Some(match e {
            Expr::Unary(u) if matches!(u.op, syn::UnOp::Not(_)) => !self.number(s, &u.expr)?,
            Expr::Paren(x) => self.number(s, &x.expr)?,
            Expr::Lit(x) => {
                if let syn::Lit::Int(i) = &x.lit {
                    i.base10_parse().unwrap()
                } else {
                    return None;
                }
            }
            Expr::Path(p) => self.constants.get(&self.resolve(s, &path(&p.path)))?.1,
            Expr::Binary(x) => {
                let a = self.number(s, &x.left)?;
                let b = self.number(s, &x.right)?;
                match x.op {
                    BinOp::Add(_) => a + b,
                    BinOp::Sub(_) => a - b,
                    BinOp::Mul(_) => a * b,
                    BinOp::Div(_) => a / b,
                    BinOp::Shl(_) => a << b,
                    _ => return None,
                }
            }
            _ => return None,
        })
    }
    pub fn ty(&self, s: &str, t: &syn::Type) -> Ty {
        use syn::Type::*;
        match t {
            Path(p) => {
                let name = path(&p.path);
                if let Some(t) = primitive(&name) {
                    return t;
                }
                let full = self.resolve(s, &name);
                if let Some(t) = self.aliases.get(&full) {
                    return t.clone();
                }
                let mut args = vec![];
                if let syn::PathArguments::AngleBracketed(a) =
                    &p.path.segments.last().unwrap().arguments
                {
                    for g in &a.args {
                        if let syn::GenericArgument::Type(t) = g {
                            args.push(Box::new(self.ty(s, t)));
                        }
                    }
                }
                match name.as_str() {
                    "Option" => Ty::Opt(args.remove(0)),
                    "Result" => Ty::Res(args.remove(0), args.remove(0)),
                    "Vec" => Ty::Vector(args.remove(0)),
                    "Box" => Ty::Heap(args.remove(0)),
                    _ => Ty::Named(full),
                }
            }
            Reference(r) => match &*r.elem {
                Slice(t) => self.ty(s, &t.elem).slice(),
                t => self.ty(s, t).reference(),
            },
            Array(a) => Ty::Array(
                Box::new(self.ty(s, &a.elem)),
                self.number(s, &a.len)
                    .unwrap_or_else(|| panic!("array size in {s}: {:?}", a.len))
                    as usize,
            ),
            Tuple(t) => Ty::Tuple(t.elems.iter().map(|t| self.ty(s, t)).collect()),
            _ => panic!("unsupported type {t:?}"),
        }
    }
    fn function(&mut self, s: &str, owner: Option<&str>, sig: &syn::Signature, body: &syn::Block) {
        let name = format!("{}::{}", owner.unwrap_or(s), sig.ident);
        let mut args = vec![];
        for p in &sig.inputs {
            match p {
                syn::FnArg::Receiver(r) => {
                    let t = Named(owner.unwrap().into());
                    args.push((
                        "self".to_string(),
                        if r.reference.is_some() {
                            t.reference()
                        } else {
                            t
                        },
                    ));
                }
                syn::FnArg::Typed(a) => {
                    let Pat::Ident(i) = &*a.pat else {
                        panic!("parameter {name}")
                    };
                    args.push((i.ident.to_string(), self.ty(s, &a.ty)));
                }
            }
        }
        let ret = match &sig.output {
            syn::ReturnType::Default => Unit,
            syn::ReturnType::Type(_, t) => self.ty(s, t),
        };
        self.funcs.insert(
            name,
            Function {
                scope: s.into(),
                args,
                ret,
                body: body.clone(),
                param: sig
                    .generics
                    .const_params()
                    .next()
                    .map(|p| p.ident.to_string()),
            },
        );
    }
    pub fn load(root: &Path, variant: &str) -> Self {
        let mut w = World::default();
        let crates = if variant == "faster" {
            vec![
                "bytes", "common", "blocks", "deflate", "inflate", "codec", "zip",
            ]
        } else {
            assert_eq!(variant, "lean_zip");
            vec![
                "bytes",
                "common",
                "lean_blocks",
                "lean_matches",
                "lean_optimal",
                "lean_deflate",
                "lean_inflate",
                "codec",
                "zip",
            ]
        };
        w.crates.extend(["core", "std", "checksum"]);
        w.crates.extend(crates.iter().copied());
        for name in crates {
            let folder = if name == "codec" {
                root.join("variants").join(variant)
            } else if name.starts_with("lean_") {
                root.join("../../third_party/lean-zip").join(name)
            } else {
                root.join(name)
            };
            let dir = folder.join("src");
            w.read(name, &dir.join("lib.rt"), &dir);
        }
        let modules = std::mem::take(&mut w.modules);
        let mut pending = vec![];
        for (s, items) in &modules {
            for i in items {
                if let syn::Item::Const(c) = i {
                    if matches!(&*c.expr, Expr::Struct(_)) {
                        w.records
                            .insert(format!("{s}::{}", c.ident), (s.clone(), (*c.expr).clone()));
                    } else if matches!(&*c.ty, syn::Type::Path(_)) {
                        pending.push((s, c));
                    }
                }
            }
        }
        while !pending.is_empty() {
            let n = pending.len();
            pending.retain(|(s, c)| {
                let Some(v) = w.number(s, &c.expr) else {
                    return true;
                };
                w.constants
                    .insert(format!("{s}::{}", c.ident), (w.ty(s, &c.ty), v));
                false
            });
            assert!(
                pending.len() < n,
                "unresolved constant {}",
                pending[0].1.ident
            );
        }
        for (s, items) in &modules {
            for i in items {
                if let syn::Item::Type(a) = i {
                    w.aliases
                        .insert(format!("{s}::{}", a.ident), w.ty(s, &a.ty));
                }
            }
        }
        for (s, items) in &modules {
            for item in items {
                use syn::Item::*;
                match item {
                    Const(c) if matches!(&*c.ty, syn::Type::Path(_)) => {}
                    Const(c) => w.static_array(s, &c.ident, &c.ty, &c.expr),
                    Static(c) => w.static_array(s, &c.ident, &c.ty, &c.expr),
                    Struct(st) => {
                        let fields = st
                            .fields
                            .iter()
                            .map(|f| (f.ident.as_ref().unwrap().to_string(), w.ty(s, &f.ty)))
                            .collect();
                        w.fields.insert(format!("{s}::{}", st.ident), fields);
                    }
                    Enum(en) => {
                        let full = format!("{s}::{}", en.ident);
                        let mut fields = vec![("tag".into(), BYTE)];
                        for (i, v) in en.variants.iter().enumerate() {
                            let name = v.ident.to_string();
                            let payload = if matches!(v.fields, syn::Fields::Named(_)) {
                                let n = format!("{full}::{name}");
                                w.fields.insert(
                                    n.clone(),
                                    v.fields
                                        .iter()
                                        .map(|f| {
                                            (f.ident.as_ref().unwrap().to_string(), w.ty(s, &f.ty))
                                        })
                                        .collect(),
                                );
                                Named(n)
                            } else {
                                Ty::Tuple(v.fields.iter().map(|f| w.ty(s, &f.ty)).collect())
                            };
                            fields.push((name.clone(), payload));
                            w.variants
                                .insert(format!("{full}::{name}"), (full.clone(), i + 1));
                        }
                        w.fields.insert(full, fields);
                    }
                    Impl(i) if i.trait_.is_none() => {
                        let Ty::Named(owner) = w.ty(s, &i.self_ty) else {
                            panic!("impl")
                        };
                        for a in &i.items {
                            if let syn::ImplItem::Fn(f) = a {
                                w.function(s, Some(&owner), &f.sig, &f.block)
                            }
                        }
                    }
                    Fn(f) => w.function(s, None, &f.sig, &f.block),
                    Use(_) | Mod(_) | Impl(_) | Type(_) => {}
                    _ => panic!("unsupported item in {s}"),
                }
            }
        }
        w
    }
    fn static_array(&mut self, s: &str, id: &syn::Ident, ty: &syn::Type, e: &Expr) {
        let t = self.ty(s, ty);
        let Array(el, n) = &t else {
            panic!("static {id}")
        };
        let values: Vec<_> = match e {
            Expr::Array(a) => a.elems.iter().map(|e| self.number(s, e).unwrap()).collect(),
            Expr::Repeat(a) => vec![self.number(s, &a.expr).unwrap(); *n],
            _ => panic!("static {id}"),
        };
        assert_eq!(values.len(), *n);
        let body = values
            .iter()
            .map(|v| format!("{} {v}", el.ir()))
            .collect::<Vec<_>>()
            .join(",");
        self.statics
            .insert(format!("{s}::{id}"), (t, format!("[{body}]")));
    }
}
