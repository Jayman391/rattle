use super::*;
use std::fmt::Write;

enum Item {
    Directive(String),
    Word(String, String),
    Mark(usize),
    Jump(usize),
    Branch(usize, &'static str, usize),
    Call(usize),
}

struct Emitter {
    items: Vec<Item>,
    labels: Vec<usize>,
    names: HashMap<String, usize>,
    end: usize,
    writer: usize,
    count: usize,
}
impl Emitter {
    fn label(&mut self) -> usize {
        let i = self.labels.len();
        self.labels.push(usize::MAX);
        i
    }
    fn mark(&mut self, l: usize) {
        self.labels[l] = self.count;
        self.items.push(Item::Mark(l));
    }
    fn directive(&mut self, s: &str) {
        self.items.push(Item::Directive(s.into()));
    }
    fn push(&mut self, item: Item) {
        self.items.push(item);
        self.count += 1;
    }
    fn word(&mut self, asm: &str, model: &str) {
        self.push(Item::Word(asm.into(), model.into()));
    }
    fn constant(&mut self, n: u8) {
        self.word(&format!("movz w0, #{n}"), &format!("constant {n}"));
    }
    fn slot(&mut self, store: bool, r: usize, i: usize) -> Result<()> {
        if i >= 12 {
            return Err("stack frame exceeds 12 local and temporary slots".into());
        }
        let (asm, model) = if store {
            ("str", "spill")
        } else {
            ("ldr", "reload")
        };
        let slot = 4 + i;
        self.word(
            &format!("{asm} w{r}, [sp, #{}]", 4 * slot),
            &format!("{model} {r} {slot}"),
        );
        Ok(())
    }
    fn pair(&mut self, a: &Expr, b: &Expr, temp: usize) -> Result<()> {
        self.expr(a, temp)?;
        self.slot(true, 0, temp)?;
        self.expr(b, temp + 1)?;
        self.slot(false, 1, temp)
    }
    fn expr(&mut self, e: &Expr, temp: usize) -> Result<()> {
        match e {
            Expr::Lit(n) => self.constant(*n),
            Expr::Var(i) => self.slot(false, 0, *i)?,
            Expr::Binary(op, a, b) => {
                self.pair(a, b, temp)?;
                let (ins, tag) = match op {
                    Op::Add => ("add", "plus"),
                    Op::Sub => ("sub", "minus"),
                    Op::Mul => ("mul", "times"),
                };
                self.word(&format!("{ins} w0,w1,w0"), &format!("instruction {tag}"));
            }
            Expr::Call(name, args) => {
                match args.as_slice() {
                    [] => (),
                    [a] => self.expr(a, temp)?,
                    [a, b] => {
                        self.expr(a, temp)?;
                        self.slot(true, 0, temp)?;
                        self.expr(b, temp + 1)?;
                        self.slot(true, 0, temp + 1)?;
                        self.slot(false, 1, temp + 1)?;
                        self.slot(false, 0, temp)?;
                    }
                    _ => unreachable!(),
                }
                self.push(Item::Call(self.names[name]));
            }
        }
        Ok(())
    }
    fn unless(&mut self, c: &Condition, temp: usize, to: usize) -> Result<()> {
        self.pair(&c.0, &c.2, temp)?;
        self.word("cmp w1,w0", "compare_regs");
        let (cc, asm) = match c.1.as_str() {
            "==" => (1, "ne"),
            "!=" => (0, "eq"),
            "<" => (2, "hs"),
            "<=" => (8, "hi"),
            ">" => (9, "ls"),
            ">=" => (3, "lo"),
            _ => unreachable!(),
        };
        self.push(Item::Branch(cc, asm, to));
        Ok(())
    }
    fn block(&mut self, b: &Block, temp: usize) -> Result<()> {
        for stmt in b {
            match stmt {
                Stmt::Set(i, e) => {
                    self.expr(e, temp)?;
                    self.slot(true, 0, *i)?;
                }
                Stmt::Tail(e) | Stmt::Return(e) => {
                    self.expr(e, temp)?;
                    self.push(Item::Jump(self.end));
                }
                Stmt::If(c, yes, no) => {
                    let otherwise = self.label();
                    let after = self.label();
                    self.unless(c, temp, otherwise)?;
                    self.block(yes, temp)?;
                    if !no.is_empty() {
                        self.push(Item::Jump(after));
                    }
                    self.mark(otherwise);
                    self.block(no, temp)?;
                    self.mark(after);
                }
                Stmt::While(c, body) => {
                    let head = self.label();
                    let exit = self.label();
                    self.mark(head);
                    self.unless(c, temp, exit)?;
                    self.block(body, temp)?;
                    self.push(Item::Jump(head));
                    self.mark(exit);
                }
                Stmt::Print(id) => {
                    self.constant(*id);
                    self.push(Item::Call(self.writer));
                }
            }
        }
        Ok(())
    }
    fn function(&mut self, f: &Function) -> Result<()> {
        let id = self.names[&f.name];
        self.mark(id);
        self.directive(&format!(".seh_proc .L{id}"));
        self.word("stp x29,x30,[sp,#-64]!", "push_pair");
        self.directive(".seh_save_fplr_x 64");
        self.word("mov x29,sp", "set_fp");
        self.directive(".seh_set_fp\n.seh_endprologue");
        for i in 0..f.parameters {
            self.slot(true, i, i)?;
        }
        self.end = self.label();
        self.block(&f.body, f.slots)?;
        self.mark(self.end);
        self.directive(".seh_startepilogue");
        self.word("ldp x29,x30,[sp],#64", "pop_pair");
        self.directive(".seh_save_fplr_x 64\n.seh_endepilogue");
        self.word("ret", "return_lr");
        self.directive(".seh_endproc");
        Ok(())
    }
    fn finish(self) -> (String, String) {
        let mut asm = String::from(".text\n.globl entry\nentry:\n");
        let mut words = Vec::new();
        for item in self.items {
            let pc = words.len();
            let (line, word) = match item {
                Item::Directive(s) => {
                    writeln!(asm, "{s}").unwrap();
                    continue;
                }
                Item::Mark(l) => {
                    writeln!(asm, ".L{l}:").unwrap();
                    continue;
                }
                Item::Word(s, w) => (s, w),
                Item::Jump(l) => (format!("b .L{l}"), format!("jump {pc} {}", self.labels[l])),
                Item::Branch(cc, s, l) => (
                    format!("b.{s} .L{l}"),
                    format!("branch {cc} {pc} {}", self.labels[l]),
                ),
                Item::Call(l) => (format!("bl .L{l}"), format!("call {pc} {}", self.labels[l])),
            };
            writeln!(asm, "  {line}").unwrap();
            words.push(word);
        }
        // Break up nested terms so larger programs don't exhaust the elaborator stack.
        let mut definitions = String::new();
        let mut code = String::from("0");
        for (i, chunk) in words.chunks(16).enumerate().rev() {
            for ins in chunk.iter().rev() {
                code = format!("(emit ({ins}) {code})");
            }
            writeln!(definitions, "abbrev pub part{i} : ℕ\npart{i} = {code}\n").unwrap();
            code = format!("part{i}");
        }
        (asm, definitions)
    }
}

pub(super) fn generate(p: &Program, answer: u8, events: &[u8], dir: &Path) -> Result<()> {
    let mut e = Emitter {
        items: vec![],
        labels: vec![],
        names: HashMap::new(),
        count: 0,
        writer: 0,
        end: 0,
    };
    for f in &p.functions {
        let l = e.label();
        e.names.insert(f.name.clone(), l);
    }
    e.writer = e.label();
    for f in &p.functions {
        e.function(f)?;
    }
    e.mark(e.writer);
    let count = e.count;
    if count > 512 {
        return Err("program exceeds 512 ARM64 instructions".into());
    }
    let (mut asm, defs) = e.finish();
    if !p.messages.is_empty() {
        asm.push_str(include_str!("write.s"));
        for msg in &p.messages {
            write!(asm, ".byte {}", msg.len()).unwrap();
            for byte in msg {
                write!(asm, ",{byte}").unwrap();
            }
            writeln!(asm, "\n.space {}", 255 - msg.len()).unwrap();
        }
    }
    let stdout: Vec<u8> = events
        .iter()
        .flat_map(|i| p.messages[*i as usize - 1].iter().copied())
        .collect();
    let write =
        |name: &str, bytes: &[u8]| fs::write(dir.join(name), bytes).map_err(|e| e.to_string());
    write("entry.s", asm.as_bytes())?;
    write("program.antt", defs.as_bytes())?;
    write("expected.txt", &stdout)?;
    let ids = events
        .iter()
        .map(u8::to_string)
        .collect::<Vec<_>>()
        .join(",");
    write(
        "program.json",
        format!(
            r#"{{"words":{count},"messages":{},"exit":{answer},"events":[{ids}]}}"#,
            p.messages.len()
        )
        .as_bytes(),
    )
}
