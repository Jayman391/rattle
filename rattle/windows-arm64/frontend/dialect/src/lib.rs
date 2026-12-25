//! Windows front end for the executable Rattle dialect. Each compilation
//! receives a crate root and expands its module tree into the compiler AST.
mod syntax;

use proc_macro::TokenStream;
use quote::quote;
use std::path::Path;
use syn::{
    parse_quote,
    visit_mut::{self, VisitMut},
    Item, UseTree,
};

struct Lower;

fn runtime(root: &str, member: &str) -> bool {
    matches!((root, member), ("std", "io" | "env") | ("core", "simd"))
}

impl VisitMut for Lower {
    fn visit_path_mut(&mut self, p: &mut syn::Path) {
        if p.segments.len() > 1
            && runtime(
                &p.segments[0].ident.to_string(),
                &p.segments[1].ident.to_string(),
            )
        {
            p.segments[0].ident = parse_quote!(rt_std);
        }
        visit_mut::visit_path_mut(self, p);
    }

    fn visit_item_use_mut(&mut self, u: &mut syn::ItemUse) {
        if let UseTree::Path(base) = &mut u.tree {
            let member = match &*base.tree {
                UseTree::Path(x) => &x.ident,
                UseTree::Name(x) => &x.ident,
                _ => return,
            };
            let root = base.ident.to_string();
            let name = member.to_string();
            if runtime(&root, &name)
                || matches!(
                    (root.as_str(), name.as_str()),
                    ("std", "vec") | ("core", "slice")
                )
            {
                base.ident = parse_quote!(rt_std);
            }
        }
    }

    fn visit_attributes_mut(&mut self, attrs: &mut Vec<syn::Attribute>) {
        attrs.retain(|a| {
            let path = a.path();
            !path.is_ident("total")
                && !path.is_ident("unconfined")
                && !path.is_ident("doc")
                && !(path.is_ident("derive")
                    && a.parse_args::<syn::Ident>().is_ok_and(|x| x == "Drop"))
        });
    }
}

fn module(path: &Path, dir: &Path, depth: usize) -> Result<Vec<Item>, String> {
    if depth > 64 {
        return Err("module nesting exceeds 64".into());
    }
    let source = std::fs::read_to_string(path).map_err(|e| format!("{}: {e}", path.display()))?;
    let code = syntax::executable(&source).map_err(|e| format!("{}: {e}", path.display()))?;
    let file = syn::parse_file(&code).map_err(|e| format!("{}: {e}", path.display()))?;
    for a in file.attrs {
        if !["doc", "total", "never_panics", "dialect"]
            .iter()
            .any(|id| a.path().is_ident(id))
        {
            return Err(format!("{}: unsupported module attribute", path.display()));
        }
    }
    let filename = path.to_str().ok_or("expected a UTF-8 module path")?;
    let mut items: Vec<Item> = vec![
        parse_quote!(
            const _: &str = include_str!(#filename);
        ),
        parse_quote!(
            #[allow(unused_imports)]
            use rt_std::vec::ZeroVec as _;
        ),
    ];
    for mut item in file.items {
        match &mut item {
            Item::Mod(m) if m.content.is_none() => {
                let name = m.ident.to_string();
                let children =
                    module(&dir.join(format!("{name}.rt")), &dir.join(&name), depth + 1)?;
                m.content = Some((Default::default(), children));
                m.semi = None;
            }
            Item::Use(u) if u.tree == parse_quote!(core::marker::Model) => continue,
            Item::Impl(i)
                if i.trait_
                    .as_ref()
                    .is_some_and(|(_, path, _)| path.is_ident("Model")) =>
            {
                if !i.items.is_empty() {
                    return Err("executable items in a ghost model".into());
                }
                continue;
            }
            Item::Fn(f) if depth == 0 && f.sig.ident == "main" => {
                if let syn::ReturnType::Type(_, ty) = &f.sig.output {
                    if matches!(&**ty,syn::Type::Path(p) if p.path.is_ident("u8")) {
                        f.sig.ident = parse_quote!(__rt_start);
                        items.push(parse_quote!(
                            fn main() -> std::process::ExitCode {
                                __rt_start().into()
                            }
                        ));
                    }
                }
            }
            _ => {}
        }
        Lower.visit_item_mut(&mut item);
        items.push(item);
    }
    Ok(items)
}

#[proc_macro]
pub fn compile(input: TokenStream) -> TokenStream {
    let source = syn::parse_macro_input!(input as syn::LitStr).value();
    let path = Path::new(&source);
    match module(path, path.parent().unwrap(), 0) {
        Ok(items) => quote!(#(#items)*).into(),
        Err(e) => quote!(compile_error!(#e);).into(),
    }
}

/// Make a checked slice-to-FFI boundary for a static archive emitted by
/// rt-kernel. The caller supplies the same source file used to build it.
#[proc_macro]
pub fn kernel(input: TokenStream) -> TokenStream {
    let source = syn::parse_macro_input!(input as syn::LitStr).value();
    let result = std::fs::read_to_string(&source)
        .map_err(|e| e.to_string())
        .and_then(|src| syntax::executable(&src))
        .and_then(|code| syn::parse_file(&code).map_err(|e| e.to_string()));
    let file = match result {
        Ok(file) => file,
        Err(e) => return quote!(compile_error!(#e);).into(),
    };
    let mut exports = vec![];
    for item in file.items {
        if let Item::Fn(f) = item {
            if !matches!(f.vis, syn::Visibility::Public(_)) {
                continue;
            }
            let name = &f.sig.ident;
            let symbol = format!("kernel_{name}");
            exports.push(quote! {
                pub fn #name(bytes:&[u8])->u32 {
                    #[link(name="rt_kernels",kind="static")]
                    unsafe extern "C" {
                        #[link_name=#symbol]
                        fn entry(data:*const u8,len:usize)->u32;
                    }
                    // rt-kernel accepts only this public signature and guards
                    // each read against the supplied slice's actual length.
                    unsafe {entry(bytes.as_ptr(),bytes.len())}
                }
            });
        }
    }
    quote!(#(#exports)*).into()
}
