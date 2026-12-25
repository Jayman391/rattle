//! Parse Rattle's extra clauses before parsing the shared executable grammar.
//! Keep byte offsets stable for syntax diagnostics. Never inspect literal text.
use rustc_lexer::{tokenize, TokenKind::*};

pub fn executable(src: &str) -> Result<String, String> {
    let mut pos = 0;
    let tokens: Vec<_> = tokenize(src)
        .filter_map(|t| {
            let start = pos;
            pos += t.len;
            match t.kind {
                Whitespace | LineComment | BlockComment { terminated: true } => None,
                _ => Some((start, &src[start..pos])),
            }
        })
        .collect();
    let at = |i| tokens.get(i).map_or("", |&(_, s)| s);
    let mut out = src.as_bytes().to_vec();
    let mut i = 0;
    let mut assembly = false;
    while i < tokens.len() {
        let start = tokens[i].0;
        let error = |msg| {
            format!(
                "line {}: {msg}",
                src[..start].bytes().filter(|b| *b == b'\n').count() + 1
            )
        };
        let kind = at(i);
        i += 1;
        if kind == "asm" && at(i) == "fn" {
            assembly = true;
        } else {
            match kind {
                "always" if i >= 3 && at(i - 2) == "(" && at(i - 3) == "inline" => continue,
                "requires" | "ensures" | "always" => {
                    if at(i) != "{" {
                        i += 1;
                    } // optional name
                }
                "ghost" => {
                    if at(i) != "{" {
                        if !matches!(at(i + 1), ":" | "=") {
                            return Err(error("invalid ghost binding"));
                        }
                        i += 2;
                    }
                }
                "prove" if at(i) == "!" => i += 1,
                "for" if assembly && at(i).starts_with('"') => {
                    if !at(i).starts_with("\"x86-64-") {
                        return Err(error("unsupported assembly target"));
                    }
                    i += 1;
                    assembly = false;
                }
                "{" if assembly => return Err(error("missing assembly target")),
                _ => continue,
            }
            if at(i) != "{" {
                return Err(error("expected a braced clause"));
            }
            i += 1;
            let mut depth = 1;
            while depth != 0 {
                match at(i) {
                    "" => return Err(error("unterminated clause")),
                    "{" => depth += 1,
                    "}" => depth -= 1,
                    _ => {}
                }
                i += 1;
            }
            match kind {
                "ghost" if matches!(at(i), "," | ";") => i += 1,
                "prove" if at(i) == ";" => i += 1,
                "for" if at(i) != "{" => return Err(error("assembly requires a portable body")),
                _ => {}
            }
        }
        let end = tokens[i - 1].0 + at(i - 1).len();
        for b in &mut out[start..end] {
            if *b != b'\n' {
                *b = b' ';
            }
        }
    }
    if assembly {
        return Err("unclosed assembly function".into());
    }
    Ok(String::from_utf8(out).unwrap())
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn lexical_boundaries() {
        let input = r#"fn f() requires p { ∀ x { y } } ensures { ⊤ } {
            // requires { not a contract }
            let s = "ghost { x }"; /* } */
            prove! { record { x = 1 } };
            for i in 0..2 { println!("{}",s); }
        }"#;
        let code = executable(input).unwrap();
        assert_eq!(input.len(), code.len());
        assert!(code.contains("\"ghost { x }\""));
        assert!(code.contains("for i in 0..2"));
        syn::parse_file(&code).unwrap();
    }
    #[test]
    fn reject_missing_body_or_delimiter() {
        assert!(executable("asm fn f() for \"x86-64-v4\" { code }").is_err());
        assert!(executable("fn f() ensures { x ").is_err());
    }
}
