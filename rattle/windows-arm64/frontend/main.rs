//! Parser and reference evaluator for closed ARM64 test programs.
mod backend;
use std::{collections::HashMap, env, fs, path::Path};

type Result<T> = std::result::Result<T, String>;
type Locals = [u8; 12];

#[derive(Clone, Copy)]
enum Op {
    Add,
    Sub,
    Mul,
}

enum Expr {
    Lit(u8),
    Var(usize),
    Binary(Op, Box<Expr>, Box<Expr>),
    Call(String, Vec<Expr>),
}

struct Condition(Expr, String, Expr);
enum Stmt {
    Set(usize, Expr),
    If(Condition, Block, Block),
    While(Condition, Block),
    Return(Expr),
    Tail(Expr),
    Print(u8),
}
type Block = Vec<Stmt>;
struct Function {
    name: String,
    parameters: usize,
    slots: usize,
    body: Block,
}
struct Program {
    functions: Vec<Function>,
    messages: Vec<Vec<u8>>,
}

fn tokens(mut text: &str) -> Result<Vec<String>> {
    let mut result = Vec::new();
    while !text.trim_start().is_empty() {
        text = text.trim_start();
        if text.starts_with("//") {
            text = text.split_once('\n').map_or("", |(_, tail)| tail);
            continue;
        }
        let bytes = text.as_bytes();
        let size = if bytes[0] == b'"' {
            let mut end = 1;
            loop {
                match bytes.get(end) {
                    None | Some(b'\n' | b'\r') => return Err("unterminated string".into()),
                    Some(b'"') => break end + 1,
                    Some(b'\\') => end += 2,
                    _ => end += 1,
                }
            }
        } else if bytes[0].is_ascii_alphanumeric() || bytes[0] == b'_' {
            bytes
                .iter()
                .take_while(|c| c.is_ascii_alphanumeric() || **c == b'_')
                .count()
        } else if ["->", "==", "!=", "<=", ">=", "+=", "-=", "*="]
            .iter()
            .any(|op| text.starts_with(op))
        {
            2
        } else if b"(),;{}:+-*!=<>#[]".contains(&bytes[0]) {
            1
        } else {
            return Err(format!("invalid character at {:?}", text.chars().next()));
        };
        result.push(text[..size].to_owned());
        text = &text[size..];
    }
    Ok(result)
}

fn literal(s: &str) -> Result<Vec<u8>> {
    let Some(s) = s.strip_prefix('"').and_then(|s| s.strip_suffix('"')) else {
        return Err("print! requires a string literal".into());
    };
    let mut bytes = s.bytes();
    let mut out = Vec::new();
    while let Some(c) = bytes.next() {
        out.push(match c {
            b'\\' => match bytes.next() {
                Some(b'n') => b'\n',
                Some(b'r') => b'\r',
                Some(b't') => b'\t',
                Some(c @ (b'"' | b'\\')) => c,
                _ => return Err("unsupported string escape".into()),
            },
            b'{' | b'}' => return Err("format placeholders are unsupported".into()),
            _ => c,
        });
    }
    Ok(out)
}

#[derive(Default)]
struct Parser {
    input: Vec<String>,
    names: HashMap<String, (usize, bool)>,
    next: usize,
    high: usize,
    calls: Vec<(String, usize)>,
    messages: Vec<Vec<u8>>,
}
impl Parser {
    fn peek(&self) -> &str {
        self.input.last().map_or("", String::as_str)
    }
    fn take(&mut self) -> Result<String> {
        self.input.pop().ok_or("unexpected end of file".into())
    }
    fn eat(&mut self, s: &str) -> bool {
        if self.peek() != s {
            return false;
        }
        self.input.pop();
        true
    }
    fn expect(&mut self, s: &str) -> Result<()> {
        if self.eat(s) {
            Ok(())
        } else {
            Err(format!("expected {s}, found {:?}", self.peek()))
        }
    }
    fn ident(&mut self) -> Result<String> {
        let s = self.take()?;
        if !s.as_bytes()[0].is_ascii_alphabetic()
            || matches!(
                s.as_str(),
                "fn" | "if"
                    | "else"
                    | "while"
                    | "let"
                    | "mut"
                    | "return"
                    | "true"
                    | "false"
                    | "loop"
                    | "break"
                    | "continue"
            )
        {
            return Err(format!("expected identifier, found {s}"));
        }
        Ok(s)
    }
    fn bind(&mut self, name: String, mutable: bool) -> Result<usize> {
        if self.next >= 12 {
            return Err("too many live locals".into());
        }
        let slot = self.next;
        self.next += 1;
        self.high = self.high.max(self.next);
        self.names.insert(name, (slot, mutable));
        Ok(slot)
    }
    fn expr(&mut self, min: u8, depth: u8) -> Result<Expr> {
        if depth > 48 {
            return Err("expression nesting limit exceeded".into());
        }
        let mut left = if self.eat("(") {
            let e = self.expr(0, depth + 1)?;
            self.expect(")")?;
            e
        } else if self.peek().starts_with(|c: char| c.is_ascii_digit()) {
            let number = self.take()?;
            Expr::Lit(
                number
                    .parse()
                    .map_err(|_| format!("invalid u8 literal {number}"))?,
            )
        } else {
            let name = self.ident()?;
            if self.eat("(") {
                let mut args = Vec::new();
                if !self.eat(")") {
                    loop {
                        args.push(self.expr(0, depth + 1)?);
                        if self.eat(")") {
                            break;
                        }
                        self.expect(",")?;
                    }
                }
                self.calls.push((name.clone(), args.len()));
                Expr::Call(name, args)
            } else {
                Expr::Var(
                    self.names
                        .get(&name)
                        .ok_or_else(|| format!("unknown variable {name}"))?
                        .0,
                )
            }
        };
        loop {
            let (op, prec) = match self.peek() {
                "+" => (Op::Add, 1),
                "-" => (Op::Sub, 1),
                "*" => (Op::Mul, 2),
                _ => break,
            };
            if prec <= min {
                break;
            }
            self.take()?;
            left = Expr::Binary(op, Box::new(left), Box::new(self.expr(prec, depth + 1)?));
        }
        Ok(left)
    }
    fn condition(&mut self) -> Result<Condition> {
        let lhs = self.expr(0, 0)?;
        let op = self.take()?;
        if !matches!(op.as_str(), "==" | "!=" | "<" | "<=" | ">" | ">=") {
            return Err("expected comparison".into());
        }
        Ok(Condition(lhs, op, self.expr(0, 0)?))
    }
    fn block(&mut self, depth: u8) -> Result<Block> {
        if depth > 24 {
            return Err("block nesting limit exceeded".into());
        }
        self.expect("{")?;
        let outer = (self.names.clone(), self.next);
        let mut body = Vec::new();
        while !self.eat("}") {
            let stmt = match self.peek() {
                "let" => {
                    self.take()?;
                    let mutable = self.eat("mut");
                    let name = self.ident()?;
                    self.expect(":")?;
                    self.expect("u8")?;
                    self.expect("=")?;
                    let value = self.expr(0, 0)?;
                    self.expect(";")?;
                    Stmt::Set(self.bind(name, mutable)?, value)
                }
                "if" => {
                    self.take()?;
                    let cond = self.condition()?;
                    let yes = self.block(depth + 1)?;
                    let no = if self.eat("else") {
                        self.block(depth + 1)?
                    } else {
                        vec![]
                    };
                    Stmt::If(cond, yes, no)
                }
                "while" => {
                    self.take()?;
                    let cond = self.condition()?;
                    Stmt::While(cond, self.block(depth + 1)?)
                }
                "print" | "println"
                    if self.input.iter().rev().nth(1).map(String::as_str) == Some("!") =>
                {
                    let newline = self.take()? == "println";
                    self.expect("!")?;
                    self.expect("(")?;
                    let mut msg = literal(&self.take()?)?;
                    if newline {
                        msg.push(b'\n');
                    }
                    if msg.len() > 255 || self.messages.len() >= 255 {
                        return Err("message limit exceeded".into());
                    }
                    self.expect(")")?;
                    self.expect(";")?;
                    self.messages.push(msg);
                    Stmt::Print(self.messages.len() as u8)
                }
                "return" => {
                    self.take()?;
                    let e = self.expr(0, 0)?;
                    self.expect(";")?;
                    Stmt::Return(e)
                }
                _ if self
                    .input
                    .iter()
                    .rev()
                    .nth(1)
                    .is_some_and(|s| matches!(s.as_str(), "=" | "+=" | "-=" | "*=")) =>
                {
                    let name = self.ident()?;
                    let &(slot, true) = self
                        .names
                        .get(&name)
                        .ok_or_else(|| format!("unknown variable {name}"))?
                    else {
                        return Err(format!("immutable binding {name}"));
                    };
                    let op = self.take()?;
                    let e = self.expr(0, 0)?;
                    self.expect(";")?;
                    let value = if op == "=" {
                        e
                    } else {
                        let op = match op.as_str() {
                            "+=" => Op::Add,
                            "-=" => Op::Sub,
                            _ => Op::Mul,
                        };
                        Expr::Binary(op, Box::new(Expr::Var(slot)), Box::new(e))
                    };
                    Stmt::Set(slot, value)
                }
                _ => {
                    let e = self.expr(0, 0)?;
                    if self.peek() != "}" {
                        return Err("expected tail expression or statement".into());
                    }
                    body.push(Stmt::Tail(e));
                    continue;
                }
            };
            body.push(stmt);
        }
        (self.names, self.next) = outer;
        Ok(body)
    }
    fn parse(text: &str) -> Result<Program> {
        let mut p = Parser {
            input: tokens(text)?.into_iter().rev().collect(),
            ..Default::default()
        };
        if p.input.len() > 1024 {
            return Err("program token limit exceeded".into());
        }
        let mut signatures = HashMap::new();
        let mut functions = Vec::new();
        while !p.input.is_empty() {
            p.names.clear();
            p.next = 0;
            p.high = 0;
            if p.eat("#") {
                p.expect("[")?;
                p.expect("unconfined")?;
                p.expect("]")?;
            }
            p.expect("fn")?;
            let name = p.ident()?;
            p.expect("(")?;
            if !p.eat(")") {
                loop {
                    let param = p.ident()?;
                    if p.names.contains_key(&param) {
                        return Err("duplicate parameter".into());
                    }
                    p.expect(":")?;
                    p.expect("u8")?;
                    p.bind(param, false)?;
                    if p.eat(")") {
                        break;
                    }
                    p.expect(",")?;
                }
            }
            let parameters = p.next;
            if parameters > 2 {
                return Err("functions take at most two parameters".into());
            }
            if signatures.insert(name.clone(), parameters).is_some() {
                return Err(format!("duplicate function {name}"));
            }
            p.expect("->")?;
            p.expect("u8")?;
            let body = p.block(0)?;
            if !validate(&body, true)? {
                return Err(format!("{name} may fall through without a result"));
            }
            functions.push(Function {
                name,
                parameters,
                slots: p.high,
                body,
            });
        }
        if signatures.get("main") != Some(&0) {
            return Err("expected fn main() -> u8".into());
        }
        for (name, count) in p.calls {
            if signatures.get(&name) != Some(&count) {
                return Err(format!("unknown function or wrong arity: {name}"));
            }
        }
        functions.sort_by_key(|f| f.name != "main");
        Ok(Program {
            functions,
            messages: p.messages,
        })
    }
}

// A tail value is legal only where the enclosing function returns it.
fn validate(block: &Block, tail: bool) -> Result<bool> {
    let mut returns = false;
    for (i, s) in block.iter().enumerate() {
        if returns {
            return Err("unreachable statement".into());
        }
        let last = tail && i + 1 == block.len();
        returns = match s {
            Stmt::Return(_) => true,
            Stmt::Tail(_) if last => true,
            Stmt::Tail(_) => return Err("unexpected value in statement block".into()),
            Stmt::If(_, a, b) => validate(a, last)? & validate(b, last)?,
            Stmt::While(_, b) => {
                validate(b, false)?;
                false
            }
            _ => false,
        };
    }
    Ok(returns)
}

struct Eval<'a> {
    program: &'a Program,
    fuel: usize,
    output: Vec<u8>,
}
impl Eval<'_> {
    fn tick(&mut self) -> Result<()> {
        self.fuel = self
            .fuel
            .checked_sub(1)
            .ok_or("evaluation limit exceeded")?;
        Ok(())
    }
    fn call(&mut self, name: &str, mut vars: Locals, depth: usize) -> Result<u8> {
        if depth > 32 {
            return Err("call depth exceeded".into());
        }
        let f = self
            .program
            .functions
            .iter()
            .find(|f| f.name == name)
            .unwrap();
        self.block(&f.body, &mut vars, depth)?
            .ok_or("function did not return".into())
    }
    fn expr(&mut self, e: &Expr, v: &Locals, d: usize) -> Result<u8> {
        self.tick()?;
        match e {
            Expr::Lit(n) => Ok(*n),
            Expr::Var(i) => Ok(v[*i]),
            Expr::Binary(op, a, b) => {
                let x = self.expr(a, v, d)?;
                let y = self.expr(b, v, d)?;
                match op {
                    Op::Add => x.checked_add(y),
                    Op::Sub => x.checked_sub(y),
                    Op::Mul => x.checked_mul(y),
                }
                .ok_or("u8 arithmetic out of range".into())
            }
            Expr::Call(name, args) => {
                let mut params = [0; 12];
                for (i, arg) in args.iter().enumerate() {
                    params[i] = self.expr(arg, v, d)?;
                }
                self.call(name, params, d + 1)
            }
        }
    }
    fn test(&mut self, c: &Condition, v: &Locals, d: usize) -> Result<bool> {
        let x = self.expr(&c.0, v, d)?;
        let y = self.expr(&c.2, v, d)?;
        Ok(match c.1.as_str() {
            "==" => x == y,
            "!=" => x != y,
            "<" => x < y,
            "<=" => x <= y,
            ">" => x > y,
            _ => x >= y,
        })
    }
    fn block(&mut self, body: &Block, v: &mut Locals, d: usize) -> Result<Option<u8>> {
        for s in body {
            self.tick()?;
            match s {
                Stmt::Set(i, e) => v[*i] = self.expr(e, v, d)?,
                Stmt::Return(e) | Stmt::Tail(e) => return Ok(Some(self.expr(e, v, d)?)),
                Stmt::Print(i) => {
                    if self.output.len() >= 128 {
                        return Err("output event limit exceeded".into());
                    }
                    self.output.push(*i);
                }
                Stmt::If(c, a, b) => {
                    let branch = if self.test(c, v, d)? { a } else { b };
                    if let Some(n) = self.block(branch, v, d)? {
                        return Ok(Some(n));
                    }
                }
                Stmt::While(c, b) => {
                    while self.test(c, v, d)? {
                        if let Some(n) = self.block(b, v, d)? {
                            return Ok(Some(n));
                        }
                    }
                }
            }
        }
        Ok(None)
    }
}

fn build() -> Result<()> {
    let args: Vec<_> = env::args_os().collect();
    if args.len() != 3 {
        return Err("usage: frontend SOURCE OUTPUT_DIRECTORY".into());
    }
    let source = fs::read_to_string(&args[1]).map_err(|e| e.to_string())?;
    let program = Parser::parse(&source)?;
    let mut eval = Eval {
        program: &program,
        fuel: 4096,
        output: vec![],
    };
    let answer = eval.call("main", [0; 12], 1)?;
    backend::generate(&program, answer, &eval.output, Path::new(&args[2]))
}
fn main() {
    if let Err(e) = build() {
        eprintln!("{e}");
        std::process::exit(1);
    }
}
