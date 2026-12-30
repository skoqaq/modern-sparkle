//! Pure-Rust Starlark subset powering the local Script Test (`script-test` RPC).
//! Deterministic replacement for `Native/bridge/scripttest` (go.starlark.net):
//! supports `def main(ctx, metadata)` with a Python-like indentation grammar,
//! `ctx.resolve_ip/geoip/log/in_cidr/match_provider/resolve_process_*`,
//! `ctx.rule_providers.<name>.match(metadata)` and read-only provider evaluation.

use serde_json::Value as Json;
use std::collections::HashMap;
use std::io::Read;
use std::path::{Path, PathBuf};
use std::sync::mpsc;
use std::time::Duration;

/// Step budget (Go used 1M execution steps).
const MAX_STEPS: u64 = 1_000_000;
/// Call-depth guard against native stack exhaustion.
const MAX_DEPTH: usize = 200;
/// Wall-clock deadline for the evaluator thread.
const EVAL_TIMEOUT: Duration = Duration::from_secs(12);
/// Script size cap (Go: 1 MiB).
const MAX_SCRIPT_SIZE: usize = 1 << 20;

// ---------------------------------------------------------------- lexer

#[derive(Debug, Clone, PartialEq)]
enum Tok {
    Ident(String),
    Int(i64),
    Float(f64),
    Str(String),
    Op(String),
    Newline,
    Indent,
    Dedent,
    Eof,
}

fn lex(src: &str) -> Result<Vec<Tok>, String> {
    let mut out = Vec::new();
    let mut indents: Vec<usize> = vec![0];
    let mut depth = 0usize; // bracket depth suppresses NEWLINE/INDENT
    let chars: Vec<char> = src.chars().collect();
    let mut i = 0usize;
    let mut line_started = false;
    while i < chars.len() {
        let c = chars[i];
        if depth == 0 && !line_started && (c == ' ' || c == '\t') {
            let mut col = 0usize;
            while i < chars.len() && (chars[i] == ' ' || chars[i] == '\t') {
                col += if chars[i] == '\t' { 8 } else { 1 };
                i += 1;
            }
            if i < chars.len() && chars[i] != '\n' && chars[i] != '\r' && chars[i] != '#' {
                if col > *indents.last().unwrap() {
                    indents.push(col);
                    out.push(Tok::Indent);
                } else {
                    while col < *indents.last().unwrap() {
                        indents.pop();
                        out.push(Tok::Dedent);
                        if col > *indents.last().unwrap() {
                            return Err("inconsistent indentation".into());
                        }
                    }
                }
            }
            line_started = true;
            continue;
        }
        if c == '\n' {
            if depth > 0 {
                i += 1;
                continue;
            }
            out.push(Tok::Newline);
            line_started = false;
            i += 1;
            continue;
        }
        if c == '\r' || (c == ' ' || c == '\t') {
            i += 1;
            continue;
        }
        if c == '#' {
            while i < chars.len() && chars[i] != '\n' {
                i += 1;
            }
            continue;
        }
        if c == '\\' {
            if i + 1 < chars.len() && chars[i + 1] == '\n' {
                i += 2;
                continue;
            }
            return Err("stray backslash".into());
        }
        line_started = true;
        if c == '"' || c == '\'' {
            let quote = c;
            let mut s = String::new();
            i += 1;
            if i + 1 < chars.len() && chars[i] == quote && chars[i + 1] == quote {
                i += 2;
                while i + 2 < chars.len()
                    && !(chars[i] == quote && chars[i + 1] == quote && chars[i + 2] == quote)
                {
                    s.push(chars[i]);
                    i += 1;
                }
                if i + 2 >= chars.len() {
                    return Err("unterminated triple-quoted string".into());
                }
                i += 3;
                out.push(Tok::Str(s));
                continue;
            }
            while i < chars.len() && chars[i] != quote {
                if chars[i] == '\\' {
                    if i + 1 >= chars.len() {
                        return Err("unterminated escape".into());
                    }
                    match chars[i + 1] {
                        'n' => s.push('\n'),
                        't' => s.push('\t'),
                        'r' => s.push('\r'),
                        '\\' => s.push('\\'),
                        '\'' => s.push('\''),
                        '"' => s.push('"'),
                        other => {
                            s.push('\\');
                            s.push(other);
                        }
                    }
                    i += 2;
                } else {
                    if chars[i] == '\n' {
                        return Err("unterminated string".into());
                    }
                    s.push(chars[i]);
                    i += 1;
                }
            }
            if i >= chars.len() {
                return Err("unterminated string".into());
            }
            i += 1;
            out.push(Tok::Str(s));
            continue;
        }
        if c.is_ascii_digit() {
            let mut num = String::new();
            let mut is_float = false;
            while i < chars.len()
                && (chars[i].is_ascii_digit() || chars[i] == '.' || chars[i] == '_')
            {
                if chars[i] == '.' {
                    is_float = true;
                }
                if chars[i] != '_' {
                    num.push(chars[i]);
                }
                i += 1;
            }
            if is_float {
                out.push(Tok::Float(num.parse().map_err(|_| "invalid float")?));
            } else {
                out.push(Tok::Int(num.parse().map_err(|_| "invalid integer")?));
            }
            continue;
        }
        if c.is_alphabetic() || c == '_' {
            let mut id = String::new();
            while i < chars.len() && (chars[i].is_alphanumeric() || chars[i] == '_') {
                id.push(chars[i]);
                i += 1;
            }
            out.push(Tok::Ident(id));
            continue;
        }
        let two: String = chars[i..(i + 2).min(chars.len())].iter().collect();
        if ["==", "!=", "<=", ">="].contains(&two.as_str()) {
            out.push(Tok::Op(two));
            i += 2;
            continue;
        }
        match c {
            '(' | '[' | '{' => {
                depth += 1;
                out.push(Tok::Op(c.to_string()));
            }
            ')' | ']' | '}' => {
                depth = depth.saturating_sub(1);
                out.push(Tok::Op(c.to_string()));
            }
            ':' | ',' | '.' | '=' | '+' | '-' | '*' | '/' | '%' | '<' | '>' => {
                out.push(Tok::Op(c.to_string()));
            }
            other => return Err(format!("unexpected character {other:?}")),
        }
        i += 1;
    }
    if depth > 0 {
        return Err("unterminated bracket".into());
    }
    if !out.is_empty() && !matches!(out.last(), Some(Tok::Newline)) {
        out.push(Tok::Newline);
    }
    while indents.len() > 1 {
        indents.pop();
        out.push(Tok::Dedent);
    }
    out.push(Tok::Eof);
    Ok(out)
}

// ---------------------------------------------------------------- AST

#[derive(Debug, Clone)]
enum Expr {
    Name(String),
    Str(String),
    Int(i64),
    Float(f64),
    Bool(bool),
    None_,
    List(Vec<Expr>),
    Dict(Vec<(Expr, Expr)>),
    Call(Box<Expr>, Vec<Expr>),
    Attr(Box<Expr>, String),
    Index(Box<Expr>, Box<Expr>),
    Binop(String, Box<Expr>, Box<Expr>),
    Unop(String, Box<Expr>),
}

#[derive(Debug, Clone)]
struct FuncDef {
    name: String,
    params: Vec<String>,
    body: Vec<Stmt>,
}

#[derive(Debug, Clone)]
enum Stmt {
    Func(FuncDef),
    Return(Option<Expr>),
    If(Expr, Vec<Stmt>, Vec<(Expr, Vec<Stmt>)>, Vec<Stmt>),
    Assign(String, Expr),
    Expr(Expr),
}

struct Parser<'a> {
    toks: &'a [Tok],
    pos: usize,
}

impl<'a> Parser<'a> {
    fn new(toks: &'a [Tok]) -> Self {
        Parser { toks, pos: 0 }
    }

    fn peek(&self) -> &Tok {
        &self.toks[self.pos.min(self.toks.len() - 1)]
    }

    fn next(&mut self) -> Tok {
        let t = self.toks[self.pos.min(self.toks.len() - 1)].clone();
        if self.pos < self.toks.len() {
            self.pos += 1;
        }
        t
    }

    fn eat_op(&mut self, op: &str) -> bool {
        if let Tok::Op(o) = self.peek() {
            if o == op {
                self.pos += 1;
                return true;
            }
        }
        false
    }

    fn expect_op(&mut self, op: &str) -> Result<(), String> {
        if self.eat_op(op) {
            Ok(())
        } else {
            Err(format!("expected {op:?}, found {:?}", self.peek()))
        }
    }

    fn skip_newlines(&mut self) {
        while matches!(self.peek(), Tok::Newline) {
            self.next();
        }
    }

    fn parse_program(&mut self) -> Result<Vec<Stmt>, String> {
        let mut out = Vec::new();
        self.skip_newlines();
        while !matches!(self.peek(), Tok::Eof) {
            out.push(self.parse_stmt()?);
            self.skip_newlines();
            while matches!(self.peek(), Tok::Dedent) {
                self.next();
            }
        }
        Ok(out)
    }

    fn parse_block(&mut self) -> Result<Vec<Stmt>, String> {
        self.skip_newlines();
        if !matches!(self.peek(), Tok::Indent) {
            return Err(format!("expected indented block, found {:?}", self.peek()));
        }
        self.next();
        let mut body = Vec::new();
        self.skip_newlines();
        loop {
            match self.peek() {
                Tok::Dedent => {
                    self.next();
                    break;
                }
                Tok::Eof => break,
                Tok::Newline => {
                    self.next();
                }
                _ => body.push(self.parse_stmt()?),
            }
        }
        Ok(body)
    }

    fn parse_stmt(&mut self) -> Result<Stmt, String> {
        match self.peek().clone() {
            Tok::Ident(word) if word == "def" => {
                self.next();
                let name = match self.next() {
                    Tok::Ident(n) => n,
                    other => return Err(format!("expected function name, found {other:?}")),
                };
                self.expect_op("(")?;
                let mut params = Vec::new();
                if !self.eat_op(")") {
                    loop {
                        match self.next() {
                            Tok::Ident(p) => params.push(p),
                            other => return Err(format!("expected parameter, found {other:?}")),
                        }
                        if self.eat_op(")") {
                            break;
                        }
                        self.expect_op(",")?;
                    }
                }
                self.expect_op(":")?;
                let body = self.parse_block()?;
                Ok(Stmt::Func(FuncDef { name, params, body }))
            }
            Tok::Ident(word) if word == "return" => {
                self.next();
                if matches!(self.peek(), Tok::Newline | Tok::Dedent | Tok::Eof) {
                    return Ok(Stmt::Return(None));
                }
                let e = self.parse_expr()?;
                Ok(Stmt::Return(Some(e)))
            }
            Tok::Ident(word) if word == "if" => {
                self.next();
                let cond = self.parse_expr()?;
                self.expect_op(":")?;
                let then = self.parse_block()?;
                let mut elifs = Vec::new();
                let mut else_body = Vec::new();
                loop {
                    let save = self.pos;
                    self.skip_newlines();
                    if matches!(self.peek(), Tok::Ident(w) if w == "elif") {
                        self.next();
                        let c = self.parse_expr()?;
                        self.expect_op(":")?;
                        let b = self.parse_block()?;
                        elifs.push((c, b));
                        continue;
                    }
                    if matches!(self.peek(), Tok::Ident(w) if w == "else") {
                        self.next();
                        self.expect_op(":")?;
                        else_body = self.parse_block()?;
                        break;
                    }
                    self.pos = save;
                    break;
                }
                Ok(Stmt::If(cond, then, elifs, else_body))
            }
            _ => {
                let e = self.parse_expr()?;
                if self.eat_op("=") {
                    let rhs = self.parse_expr()?;
                    let target = match &e {
                        Expr::Name(n) => n.clone(),
                        other => return Err(format!("cannot assign to {other:?}")),
                    };
                    return Ok(Stmt::Assign(target, rhs));
                }
                Ok(Stmt::Expr(e))
            }
        }
    }

    fn parse_expr(&mut self) -> Result<Expr, String> {
        self.parse_or()
    }

    fn parse_or(&mut self) -> Result<Expr, String> {
        let mut left = self.parse_and()?;
        loop {
            if matches!(self.peek(), Tok::Ident(w) if w == "or") {
                self.next();
                let right = self.parse_and()?;
                left = Expr::Binop("or".into(), Box::new(left), Box::new(right));
            } else {
                return Ok(left);
            }
        }
    }

    fn parse_and(&mut self) -> Result<Expr, String> {
        let mut left = self.parse_not()?;
        loop {
            if matches!(self.peek(), Tok::Ident(w) if w == "and") {
                self.next();
                let right = self.parse_not()?;
                left = Expr::Binop("and".into(), Box::new(left), Box::new(right));
            } else {
                return Ok(left);
            }
        }
    }

    fn parse_not(&mut self) -> Result<Expr, String> {
        if matches!(self.peek(), Tok::Ident(w) if w == "not") {
            self.next();
            let e = self.parse_not()?;
            return Ok(Expr::Unop("not".into(), Box::new(e)));
        }
        let left = self.parse_comparison()?;
        if matches!(self.peek(), Tok::Ident(w) if w == "in") {
            self.next();
            let right = self.parse_comparison()?;
            return Ok(Expr::Binop("in".into(), Box::new(left), Box::new(right)));
        }
        if matches!(self.peek(), Tok::Ident(w) if w == "not")
            && matches!(self.toks.get(self.pos + 1), Some(Tok::Ident(w)) if w == "in")
        {
            self.next();
            self.next();
            let right = self.parse_comparison()?;
            return Ok(Expr::Binop(
                "not-in".into(),
                Box::new(left),
                Box::new(right),
            ));
        }
        Ok(left)
    }

    fn parse_comparison(&mut self) -> Result<Expr, String> {
        let mut left = self.parse_arith()?;
        loop {
            if let Tok::Op(o) = self.peek() {
                let op = o.clone();
                if ["==", "!=", "<", "<=", ">", ">="].contains(&op.as_str()) {
                    self.next();
                    let right = self.parse_arith()?;
                    left = Expr::Binop(op, Box::new(left), Box::new(right));
                    continue;
                }
            }
            return Ok(left);
        }
    }

    fn parse_arith(&mut self) -> Result<Expr, String> {
        let mut left = self.parse_term()?;
        loop {
            if let Tok::Op(o) = self.peek() {
                let op = o.clone();
                if ["+", "-"].contains(&op.as_str()) {
                    self.next();
                    let right = self.parse_term()?;
                    left = Expr::Binop(op, Box::new(left), Box::new(right));
                    continue;
                }
            }
            return Ok(left);
        }
    }

    fn parse_term(&mut self) -> Result<Expr, String> {
        let mut left = self.parse_unary()?;
        loop {
            if let Tok::Op(o) = self.peek() {
                let op = o.clone();
                if ["*", "/", "%"].contains(&op.as_str()) {
                    self.next();
                    let right = self.parse_unary()?;
                    left = Expr::Binop(op, Box::new(left), Box::new(right));
                    continue;
                }
            }
            return Ok(left);
        }
    }

    fn parse_unary(&mut self) -> Result<Expr, String> {
        if let Tok::Op(o) = self.peek() {
            if o == "-" || o == "+" {
                let op = o.clone();
                self.next();
                let e = self.parse_unary()?;
                return Ok(Expr::Unop(op, Box::new(e)));
            }
        }
        self.parse_postfix()
    }

    fn parse_postfix(&mut self) -> Result<Expr, String> {
        let mut e = self.parse_atom()?;
        loop {
            match self.peek() {
                Tok::Op(o) if o == "." => {
                    self.next();
                    let name = match self.next() {
                        Tok::Ident(n) => n,
                        other => return Err(format!("expected attribute name, found {other:?}")),
                    };
                    e = Expr::Attr(Box::new(e), name);
                }
                Tok::Op(o) if o == "(" => {
                    self.next();
                    let mut args = Vec::new();
                    if !self.eat_op(")") {
                        loop {
                            args.push(self.parse_expr()?);
                            if self.eat_op(")") {
                                break;
                            }
                            self.expect_op(",")?;
                        }
                    }
                    e = Expr::Call(Box::new(e), args);
                }
                Tok::Op(o) if o == "[" => {
                    self.next();
                    let idx = self.parse_expr()?;
                    self.expect_op("]")?;
                    e = Expr::Index(Box::new(e), Box::new(idx));
                }
                _ => return Ok(e),
            }
        }
    }

    fn parse_atom(&mut self) -> Result<Expr, String> {
        match self.next() {
            Tok::Ident(w) => match w.as_str() {
                "True" => Ok(Expr::Bool(true)),
                "False" => Ok(Expr::Bool(false)),
                "None" => Ok(Expr::None_),
                other => Ok(Expr::Name(other.to_string())),
            },
            Tok::Str(s) => Ok(Expr::Str(s)),
            Tok::Int(v) => Ok(Expr::Int(v)),
            Tok::Float(v) => Ok(Expr::Float(v)),
            Tok::Op(o) if o == "(" => {
                let e = self.parse_expr()?;
                self.expect_op(")")?;
                Ok(e)
            }
            Tok::Op(o) if o == "[" => {
                let mut items = Vec::new();
                if !self.eat_op("]") {
                    loop {
                        items.push(self.parse_expr()?);
                        if self.eat_op("]") {
                            break;
                        }
                        self.expect_op(",")?;
                    }
                }
                Ok(Expr::List(items))
            }
            Tok::Op(o) if o == "{" => {
                let mut items = Vec::new();
                if !self.eat_op("}") {
                    loop {
                        let k = self.parse_expr()?;
                        self.expect_op(":")?;
                        let v = self.parse_expr()?;
                        items.push((k, v));
                        if self.eat_op("}") {
                            break;
                        }
                        self.expect_op(",")?;
                    }
                }
                Ok(Expr::Dict(items))
            }
            other => Err(format!("unexpected token {other:?}")),
        }
    }
}

// ---------------------------------------------------------------- values

#[derive(Debug, Clone)]
enum Value {
    None,
    Bool(bool),
    Int(i64),
    Float(f64),
    Str(String),
    List(Vec<Value>),
    Dict(Vec<(Value, Value)>),
    Ctx,
    ProviderObj(String),
    /// A bound method: `<name>` invoked with `receiver` as the implicit first argument.
    Bound(String, Box<Value>),
    /// A free function reference: user-defined `fn:<name>` or builtin `<name>`.
    Free(String),
}

impl Value {
    fn truthy(&self) -> bool {
        match self {
            Value::None => false,
            Value::Bool(b) => *b,
            Value::Int(i) => *i != 0,
            Value::Float(f) => *f != 0.0,
            Value::Str(s) => !s.is_empty(),
            Value::List(l) => !l.is_empty(),
            Value::Dict(d) => !d.is_empty(),
            _ => true,
        }
    }

    fn as_str(&self) -> Option<String> {
        match self {
            Value::Str(s) => Some(s.clone()),
            _ => None,
        }
    }
}

struct Interp<'a> {
    env: Vec<HashMap<String, Value>>,
    logs: Vec<String>,
    steps: u64,
    depth: usize,
    script_env: &'a ScriptEnv,
    functions: HashMap<String, FuncDef>,
}

#[derive(Clone, Debug, Default)]
pub struct ProviderSpec {
    pub name: String,
    pub r#type: String,
    pub behavior: String,
    pub format: String,
    pub path: String,
    pub payload: Vec<String>,
}

#[derive(Clone, Debug, Default)]
pub struct ScriptEnv {
    pub home: PathBuf,
    pub endpoint: String,
    pub secret: String,
    pub providers: Vec<ProviderSpec>,
}

#[derive(Debug)]
pub struct ScriptOutcome {
    pub result: Option<String>,
    pub logs: Vec<String>,
}
impl<'a> Interp<'a> {
    fn step(&mut self) -> Result<(), String> {
        self.steps += 1;
        if self.steps > MAX_STEPS {
            return Err("script test timed out (step budget)".into());
        }
        Ok(())
    }

    fn lookup(&self, name: &str) -> Option<Value> {
        for scope in self.env.iter().rev() {
            if let Some(v) = scope.get(name) {
                return Some(v.clone());
            }
        }
        None
    }

    fn assign(&mut self, name: &str, value: Value) {
        self.env
            .last_mut()
            .expect("scope stack")
            .insert(name.to_string(), value);
    }

    fn eval_stmts(&mut self, body: &[Stmt]) -> Result<Option<Value>, String> {
        for s in body {
            if let Some(v) = self.eval_stmt(s)? {
                return Ok(Some(v));
            }
        }
        Ok(None)
    }

    fn eval_stmt(&mut self, stmt: &Stmt) -> Result<Option<Value>, String> {
        self.step()?;
        match stmt {
            Stmt::Expr(e) => {
                self.eval_expr(e)?;
                Ok(None)
            }
            Stmt::Assign(name, e) => {
                let v = self.eval_expr(e)?;
                self.assign(name, v);
                Ok(None)
            }
            Stmt::Return(e) => {
                let v = match e {
                    Some(e) => Some(self.eval_expr(e)?),
                    None => Some(Value::None),
                };
                Ok(v)
            }
            Stmt::If(cond, then, elifs, else_body) => {
                if self.eval_expr(cond)?.truthy() {
                    return self.eval_stmts(then);
                }
                for (c, b) in elifs {
                    if self.eval_expr(c)?.truthy() {
                        return self.eval_stmts(b);
                    }
                }
                self.eval_stmts(else_body)
            }
            Stmt::Func(def) => {
                self.functions.insert(def.name.clone(), def.clone());
                self.assign(&def.name, Value::Free(format!("fn:{}", def.name)));
                Ok(None)
            }
        }
    }

    fn call_function(&mut self, def: &FuncDef, args: Vec<Value>) -> Result<Value, String> {
        if args.len() != def.params.len() {
            return Err(format!(
                "{}() expects {} arguments, got {}",
                def.name,
                def.params.len(),
                args.len()
            ));
        }
        self.depth += 1;
        if self.depth > MAX_DEPTH {
            self.depth -= 1;
            return Err("script test timed out (recursion limit)".into());
        }
        let mut scope = HashMap::new();
        for (p, v) in def.params.iter().zip(args) {
            scope.insert(p.clone(), v);
        }
        if let Some(ctx) = self.lookup("ctx") {
            scope.entry("ctx".to_string()).or_insert(ctx);
        }
        self.env.push(scope);
        let result = self.eval_stmts(&def.body);
        self.env.pop();
        self.depth -= 1;
        match result? {
            Some(v) => Ok(v),
            None => Ok(Value::None),
        }
    }

    fn eval_expr(&mut self, e: &Expr) -> Result<Value, String> {
        self.step()?;
        match e {
            Expr::Name(n) => {
                if let Some(v) = self.lookup(n) {
                    return Ok(v);
                }
                match n.as_str() {
                    "ctx" => Ok(Value::Ctx),
                    "len" => Ok(Value::Free("len".into())),
                    "str" => Ok(Value::Free("str".into())),
                    "int" => Ok(Value::Free("int".into())),
                    _ => Err(format!("name {n:?} is not defined")),
                }
            }
            Expr::Str(s) => Ok(Value::Str(s.clone())),
            Expr::Int(v) => Ok(Value::Int(*v)),
            Expr::Float(v) => Ok(Value::Float(*v)),
            Expr::Bool(b) => Ok(Value::Bool(*b)),
            Expr::None_ => Ok(Value::None),
            Expr::List(items) => {
                let mut out = Vec::new();
                for it in items {
                    out.push(self.eval_expr(it)?);
                }
                Ok(Value::List(out))
            }
            Expr::Dict(items) => {
                let mut out = Vec::new();
                for (k, v) in items {
                    out.push((self.eval_expr(k)?, self.eval_expr(v)?));
                }
                Ok(Value::Dict(out))
            }
            Expr::Binop(op, l, r) => self.eval_binop(op, l, r),
            Expr::Unop(op, x) => {
                let v = self.eval_expr(x)?;
                match op.as_str() {
                    "not" => Ok(Value::Bool(!v.truthy())),
                    "-" => match v {
                        Value::Int(i) => Ok(Value::Int(-i)),
                        Value::Float(f) => Ok(Value::Float(-f)),
                        other => Err(format!("cannot negate {other:?}")),
                    },
                    "+" => match v {
                        Value::Int(_) | Value::Float(_) => Ok(v),
                        other => Err(format!("cannot unary-plus {other:?}")),
                    },
                    other => Err(format!("unsupported unary op {other:?}")),
                }
            }
            Expr::Attr(obj, name) => {
                let base = self.eval_expr(obj)?;
                self.eval_attr(base, name)
            }
            Expr::Index(obj, idx) => {
                let base = self.eval_expr(obj)?;
                let key = self.eval_expr(idx)?;
                match base {
                    Value::List(items) => {
                        let i = match key {
                            Value::Int(i) if i >= 0 && (i as usize) < items.len() => i as usize,
                            Value::Int(i) if i < 0 && ((-i) as usize) <= items.len() => {
                                items.len() - (-i) as usize
                            }
                            _ => return Err("list index out of range".into()),
                        };
                        Ok(items[i].clone())
                    }
                    Value::Dict(pairs) => {
                        for (k, v) in &pairs {
                            if value_eq(k, &key) {
                                return Ok(v.clone());
                            }
                        }
                        Err(format!("key {key:?} not found"))
                    }
                    Value::Str(s) => {
                        let i = match key {
                            Value::Int(i) => i,
                            _ => return Err("string index must be an int".into()),
                        };
                        let chars: Vec<char> = s.chars().collect();
                        let idx = if i >= 0 {
                            i as usize
                        } else {
                            chars
                                .len()
                                .checked_sub((-i) as usize)
                                .ok_or("index out of range")?
                        };
                        chars
                            .get(idx)
                            .map(|c| Value::Str(c.to_string()))
                            .ok_or_else(|| "string index out of range".to_string())
                    }
                    other => Err(format!("cannot index {other:?}")),
                }
            }
            Expr::Call(callee, args) => {
                let callee_v = self.eval_expr(callee)?;
                let mut arg_v = Vec::new();
                for a in args {
                    arg_v.push(self.eval_expr(a)?);
                }
                self.eval_call(callee_v, arg_v)
            }
        }
    }

    fn eval_attr(&mut self, base: Value, name: &str) -> Result<Value, String> {
        self.step()?;
        match base {
            Value::Ctx => match name {
                "resolve_ip" => Ok(Value::Bound("ctx.resolve_ip".into(), Box::new(Value::Ctx))),
                "geoip" => Ok(Value::Bound("ctx.geoip".into(), Box::new(Value::Ctx))),
                "log" => Ok(Value::Bound("ctx.log".into(), Box::new(Value::Ctx))),
                "in_cidr" => Ok(Value::Bound("ctx.in_cidr".into(), Box::new(Value::Ctx))),
                "match_provider" => Ok(Value::Bound(
                    "ctx.match_provider".into(),
                    Box::new(Value::Ctx),
                )),
                "resolve_process_name" => Ok(Value::Bound(
                    "ctx.resolve_process_name".into(),
                    Box::new(Value::Ctx),
                )),
                "resolve_process_path" => Ok(Value::Bound(
                    "ctx.resolve_process_path".into(),
                    Box::new(Value::Ctx),
                )),
                "rule_providers" => {
                    let mut pairs = Vec::new();
                    for p in &self.script_env.providers {
                        pairs.push((
                            Value::Str(p.name.clone()),
                            Value::ProviderObj(p.name.clone()),
                        ));
                    }
                    Ok(Value::Dict(pairs))
                }
                "proxy_providers" => Ok(Value::Dict(Vec::new())),
                other => Err(format!("context has no attribute {other:?}")),
            },
            Value::Dict(pairs) => match name {
                "get" => Ok(Value::Bound(
                    "dict.get".into(),
                    Box::new(Value::Dict(pairs)),
                )),
                "keys" => Ok(Value::List(pairs.into_iter().map(|(k, _)| k).collect())),
                "values" => Ok(Value::List(pairs.into_iter().map(|(_, v)| v).collect())),
                other => Err(format!("dict has no attribute {other:?}")),
            },
            Value::ProviderObj(pname) => match name {
                "match" => Ok(Value::Bound(
                    "provider.match".into(),
                    Box::new(Value::ProviderObj(pname)),
                )),
                other => Err(format!("provider has no attribute {other:?}")),
            },
            other => Err(format!("{other:?} has no attribute {name:?}")),
        }
    }

    fn eval_binop(&mut self, op: &str, l: &Expr, r: &Expr) -> Result<Value, String> {
        match op {
            "and" => {
                let lv = self.eval_expr(l)?;
                if !lv.truthy() {
                    return Ok(lv);
                }
                self.eval_expr(r)
            }
            "or" => {
                let lv = self.eval_expr(l)?;
                if lv.truthy() {
                    return Ok(lv);
                }
                self.eval_expr(r)
            }
            _ => {
                let lv = self.eval_expr(l)?;
                let rv = self.eval_expr(r)?;
                binop_values(op, lv, rv)
            }
        }
    }

    fn eval_call(&mut self, callee: Value, args: Vec<Value>) -> Result<Value, String> {
        self.step()?;
        match callee {
            Value::Bound(name, recv) => self.call_method(&name, *recv, args),
            Value::Free(name) => {
                if let Some(rest) = name.strip_prefix("fn:") {
                    let def = self
                        .functions
                        .get(rest)
                        .cloned()
                        .ok_or_else(|| format!("function {rest:?} is not defined"))?;
                    return self.call_function(&def, args);
                }
                self.call_builtin(&name, args)
            }
            Value::ProviderObj(pname) => Err(format!("provider {pname:?} is not callable")),
            Value::Ctx => Err("context is not callable".into()),
            other => Err(format!("{other:?} is not callable")),
        }
    }

    fn call_method(&mut self, name: &str, recv: Value, args: Vec<Value>) -> Result<Value, String> {
        match name {
            "ctx.log" => {
                let msg = args.first().map(value_to_display).unwrap_or_default();
                if self.logs.len() < 256 {
                    self.logs.push(msg);
                }
                Ok(Value::None)
            }
            "ctx.resolve_ip" => {
                let host = args
                    .first()
                    .and_then(|v| v.as_str())
                    .ok_or("resolve_ip expects a host string")?;
                if host.parse::<std::net::IpAddr>().is_ok() {
                    return Ok(Value::Str(host));
                }
                Ok(Value::Str(self.query_dns(&host).unwrap_or_default()))
            }
            "ctx.geoip" => {
                let ip = args
                    .first()
                    .and_then(|v| v.as_str())
                    .ok_or("geoip expects an IP string")?;
                Ok(Value::Str(self.geoip(&ip)?))
            }
            "ctx.in_cidr" => {
                let ip = args
                    .first()
                    .and_then(|v| v.as_str())
                    .ok_or("in_cidr expects an IP string")?;
                let cidr = args
                    .get(1)
                    .and_then(|v| v.as_str())
                    .ok_or("in_cidr expects a CIDR string")?;
                Ok(Value::Bool(network_match(&cidr, &ip)))
            }
            "ctx.match_provider" => {
                let pname = args
                    .first()
                    .and_then(|v| v.as_str())
                    .ok_or("match_provider expects a provider name")?;
                let metadata = args
                    .get(1)
                    .cloned()
                    .ok_or("match_provider expects metadata")?;
                let spec = self
                    .script_env
                    .providers
                    .iter()
                    .find(|p| p.name == pname)
                    .cloned()
                    .ok_or_else(|| format!("unknown rule provider {pname:?}"))?;
                Ok(Value::Bool(
                    spec.matches_values(&self.script_env.home, &metadata)?,
                ))
            }
            "ctx.resolve_process_name" => {
                let md = args.first().cloned().unwrap_or(Value::Dict(vec![]));
                let path = dict_str(&md, "process_path");
                if path.is_empty() {
                    return Ok(Value::Str(String::new()));
                }
                let base = Path::new(&path.replace('\\', "/"))
                    .file_name()
                    .map(|n| n.to_string_lossy().to_string())
                    .unwrap_or_default();
                Ok(Value::Str(base))
            }
            "ctx.resolve_process_path" => {
                let md = args.first().cloned().unwrap_or(Value::Dict(vec![]));
                Ok(Value::Str(dict_str(&md, "process_path")))
            }
            "provider.match" => {
                let Value::ProviderObj(pname) = recv else {
                    return Err("provider.match requires a provider object".into());
                };
                let metadata = args.first().cloned().ok_or("match expects metadata")?;
                let spec = self
                    .script_env
                    .providers
                    .iter()
                    .find(|p| p.name == pname)
                    .cloned()
                    .ok_or_else(|| format!("unknown rule provider {pname:?}"))?;
                Ok(Value::Bool(
                    spec.matches_values(&self.script_env.home, &metadata)?,
                ))
            }
            "dict.get" => {
                let key = args.first().cloned().ok_or("get expects a key")?;
                let default = args.get(1).cloned().unwrap_or(Value::None);
                if let Value::Dict(pairs) = recv {
                    for (k, v) in pairs {
                        if value_eq(&k, &key) {
                            return Ok(v);
                        }
                    }
                }
                Ok(default)
            }
            other => Err(format!("unknown method {other:?}")),
        }
    }

    fn call_builtin(&mut self, name: &str, args: Vec<Value>) -> Result<Value, String> {
        match name {
            "len" => match args.first() {
                Some(Value::List(l)) => Ok(Value::Int(l.len() as i64)),
                Some(Value::Dict(d)) => Ok(Value::Int(d.len() as i64)),
                Some(Value::Str(s)) => Ok(Value::Int(s.chars().count() as i64)),
                other => Err(format!("len() of {other:?} is not supported")),
            },
            "str" => Ok(Value::Str(
                args.first().map(value_to_display).unwrap_or_default(),
            )),
            "int" => match args.first() {
                Some(Value::Int(i)) => Ok(Value::Int(*i)),
                Some(Value::Float(f)) => Ok(Value::Int(*f as i64)),
                Some(Value::Str(s)) => s
                    .trim()
                    .parse::<i64>()
                    .map(Value::Int)
                    .map_err(|_| format!("int() cannot parse {s:?}")),
                other => Err(format!("int() of {other:?} is not supported")),
            },
            other => Err(format!("unknown function {other:?}")),
        }
    }

    fn query_dns(&mut self, host: &str) -> Option<String> {
        if self.script_env.endpoint.is_empty() {
            return None;
        }
        let agent = ureq::AgentBuilder::new()
            .timeout(Duration::from_secs(4))
            .build();
        for t in ["A", "AAAA"] {
            let url = format!(
                "http://{}/dns/query?name={}&type={}",
                self.script_env.endpoint,
                urlencode(host),
                t
            );
            let resp = agent
                .get(&url)
                .set(
                    "Authorization",
                    &format!("Bearer {}", self.script_env.secret),
                )
                .call()
                .ok()?;
            if resp.status() != 200 {
                continue;
            }
            let mut body = Vec::new();
            resp.into_reader()
                .take(1 << 20)
                .read_to_end(&mut body)
                .ok()?;
            let json: Json = serde_json::from_slice(&body).ok()?;
            if let Some(answers) = json.get("Answer").and_then(|a| a.as_array()) {
                for a in answers {
                    if let Some(data) = a.get("data").and_then(|d| d.as_str()) {
                        if data.parse::<std::net::IpAddr>().is_ok() {
                            return Some(data.to_string());
                        }
                    }
                }
            }
        }
        None
    }

    fn geoip(&mut self, ip: &str) -> Result<String, String> {
        let addr: std::net::IpAddr = ip
            .parse()
            .map_err(|_| format!("geoip expects an IP, got {ip:?}"))?;
        if addr.is_loopback() || addr.is_unspecified() || is_private(&addr) || is_link_local(&addr)
        {
            return Ok("LAN".into());
        }
        for name in ["Country.mmdb", "geoip.metadb", "geoip.mmdb"] {
            let path = self.script_env.home.join(name);
            if !path.exists() {
                continue;
            }
            let reader = maxminddb::Reader::open_readfile(&path)
                .map_err(|e| format!("GeoIP database: {e}"))?;
            return lookup_country(&reader, addr).map(|c| c.to_uppercase());
        }
        Err("GeoIP database is unavailable in the core directory".into())
    }
}

fn lookup_country(
    reader: &maxminddb::Reader<Vec<u8>>,
    addr: std::net::IpAddr,
) -> Result<String, String> {
    let missing = || "Address not found in database".to_string();
    match reader.metadata().database_type.as_str() {
        "sing-geoip" => reader
            .lookup(addr)
            .map_err(|e| e.to_string())?
            .decode::<String>()
            .map_err(|e| e.to_string())?
            .ok_or_else(missing),
        "Meta-geoip0" => {
            let lookup = reader.lookup(addr).map_err(|e| e.to_string())?;
            let list: Vec<String> = lookup
                .decode()
                .map_err(|e| e.to_string())?
                .ok_or_else(missing)?;
            Ok(list.first().cloned().unwrap_or_default())
        }
        _ => {
            #[derive(serde::Deserialize)]
            struct Item {
                #[serde(default)]
                country: Country,
            }
            #[derive(serde::Deserialize, Default)]
            struct Country {
                #[serde(default, rename = "iso_code")]
                iso: String,
            }
            let lookup = reader.lookup(addr).map_err(|e| e.to_string())?;
            let item: Item = lookup
                .decode()
                .map_err(|e| e.to_string())?
                .ok_or_else(missing)?;
            Ok(item.country.iso)
        }
    }
}

fn is_private(addr: &std::net::IpAddr) -> bool {
    match addr {
        std::net::IpAddr::V4(v4) => v4.is_private(),
        std::net::IpAddr::V6(v6) => (v6.segments()[0] & 0xfe00) == 0xfc00,
    }
}

fn is_link_local(addr: &std::net::IpAddr) -> bool {
    match addr {
        std::net::IpAddr::V4(v4) => v4.is_link_local(),
        std::net::IpAddr::V6(v6) => (v6.segments()[0] & 0xffc0) == 0xfe80,
    }
}

fn urlencode(s: &str) -> String {
    let mut out = String::new();
    for b in s.bytes() {
        if b.is_ascii_alphanumeric() || matches!(b, b'-' | b'_' | b'.' | b'~') {
            out.push(b as char);
        } else {
            out.push_str(&format!("%{b:02X}"));
        }
    }
    out
}

fn value_to_display(v: &Value) -> String {
    match v {
        Value::None => "None".into(),
        Value::Bool(b) => (if *b { "True" } else { "False" }).into(),
        Value::Int(i) => i.to_string(),
        Value::Float(f) => f.to_string(),
        Value::Str(s) => s.clone(),
        Value::List(l) => {
            let items: Vec<String> = l.iter().map(value_to_display).collect();
            format!("[{}]", items.join(", "))
        }
        Value::Dict(d) => {
            let items: Vec<String> = d
                .iter()
                .map(|(k, v)| format!("{}: {}", value_to_display(k), value_to_display(v)))
                .collect();
            format!("{{{}}}", items.join(", "))
        }
        Value::Ctx => "ctx".into(),
        Value::ProviderObj(n) => format!("provider({n})"),
        Value::Bound(n, _) => format!("<bound {n}>"),
        Value::Free(n) => format!("<function {n}>"),
    }
}

fn value_eq(a: &Value, b: &Value) -> bool {
    match (a, b) {
        (Value::None, Value::None) => true,
        (Value::Bool(x), Value::Bool(y)) => x == y,
        (Value::Int(x), Value::Int(y)) => x == y,
        (Value::Float(x), Value::Float(y)) => x == y,
        (Value::Int(x), Value::Float(y)) | (Value::Float(y), Value::Int(x)) => (*x as f64) == *y,
        (Value::Str(x), Value::Str(y)) => x == y,
        (Value::List(x), Value::List(y)) => {
            x.len() == y.len() && x.iter().zip(y).all(|(a, b)| value_eq(a, b))
        }
        (Value::Dict(x), Value::Dict(y)) => {
            x.len() == y.len()
                && x.iter()
                    .all(|(k, v)| y.iter().any(|(k2, v2)| value_eq(k, k2) && value_eq(v, v2)))
        }
        _ => false,
    }
}

fn compare(op: &str, a: &Value, b: &Value) -> Result<Value, String> {
    let ord = |a: &Value, b: &Value| -> Result<std::cmp::Ordering, String> {
        match (a, b) {
            (Value::Int(x), Value::Int(y)) => Ok(x.cmp(y)),
            (Value::Float(x), Value::Float(y)) => {
                Ok(x.partial_cmp(y).unwrap_or(std::cmp::Ordering::Equal))
            }
            (Value::Int(x), Value::Float(y)) => Ok((*x as f64)
                .partial_cmp(y)
                .unwrap_or(std::cmp::Ordering::Equal)),
            (Value::Float(x), Value::Int(y)) => Ok(x
                .partial_cmp(&(*y as f64))
                .unwrap_or(std::cmp::Ordering::Equal)),
            (Value::Str(x), Value::Str(y)) => Ok(x.cmp(y)),
            other => Err(format!("cannot compare {other:?}")),
        }
    };
    let o = ord(a, b)?;
    let v = match op {
        "==" => o.is_eq(),
        "!=" => !o.is_eq(),
        "<" => o.is_lt(),
        "<=" => o.is_le(),
        ">" => o.is_gt(),
        ">=" => o.is_ge(),
        other => return Err(format!("unsupported comparison {other:?}")),
    };
    Ok(Value::Bool(v))
}

fn binop_values(op: &str, lv: Value, rv: Value) -> Result<Value, String> {
    match op {
        "==" => Ok(Value::Bool(value_eq(&lv, &rv))),
        "!=" => Ok(Value::Bool(!value_eq(&lv, &rv))),
        "<" | "<=" | ">" | ">=" => compare(op, &lv, &rv),
        "in" | "not-in" => {
            let found = match &rv {
                Value::Str(s) => {
                    let needle = lv.as_str().ok_or("'in' on strings needs a string")?;
                    s.contains(&needle)
                }
                Value::List(items) => items.iter().any(|i| value_eq(i, &lv)),
                Value::Dict(pairs) => pairs.iter().any(|(k, _)| value_eq(k, &lv)),
                other => return Err(format!("'in' not supported on {other:?}")),
            };
            Ok(Value::Bool(if op == "in" { found } else { !found }))
        }
        "+" => match (&lv, &rv) {
            (Value::Str(a), Value::Str(b)) => Ok(Value::Str(format!("{a}{b}"))),
            (Value::Int(a), Value::Int(b)) => Ok(Value::Int(a + b)),
            (Value::Float(a), Value::Float(b)) => Ok(Value::Float(a + b)),
            (Value::Int(a), Value::Float(b)) => Ok(Value::Float(*a as f64 + b)),
            (Value::Float(a), Value::Int(b)) => Ok(Value::Float(a + *b as f64)),
            (Value::List(a), Value::List(b)) => {
                let mut out = a.clone();
                out.extend(b.clone());
                Ok(Value::List(out))
            }
            other => Err(format!("cannot add {other:?}")),
        },
        "-" => match (&lv, &rv) {
            (Value::Int(a), Value::Int(b)) => Ok(Value::Int(a - b)),
            (Value::Float(a), Value::Float(b)) => Ok(Value::Float(a - b)),
            (Value::Int(a), Value::Float(b)) => Ok(Value::Float(*a as f64 - b)),
            (Value::Float(a), Value::Int(b)) => Ok(Value::Float(a - *b as f64)),
            other => Err(format!("cannot subtract {other:?}")),
        },
        "*" => match (&lv, &rv) {
            (Value::Int(a), Value::Int(b)) => Ok(Value::Int(a * b)),
            (Value::Float(a), Value::Float(b)) => Ok(Value::Float(a * b)),
            (Value::Int(a), Value::Float(b)) => Ok(Value::Float(*a as f64 * b)),
            (Value::Float(a), Value::Int(b)) => Ok(Value::Float(a * *b as f64)),
            other => Err(format!("cannot multiply {other:?}")),
        },
        "/" | "//" => match (&lv, &rv) {
            (Value::Int(a), Value::Int(b)) => {
                if *b == 0 {
                    return Err("division by zero".into());
                }
                if op == "//" {
                    Ok(Value::Int(a / b))
                } else {
                    Ok(Value::Float(*a as f64 / *b as f64))
                }
            }
            (Value::Float(a), Value::Float(b)) => {
                if *b == 0.0 {
                    return Err("division by zero".into());
                }
                let q = a / b;
                Ok(if op == "//" {
                    Value::Float(q.floor())
                } else {
                    Value::Float(q)
                })
            }
            (Value::Int(a), Value::Float(b)) => {
                if *b == 0.0 {
                    return Err("division by zero".into());
                }
                let q = *a as f64 / b;
                Ok(if op == "//" {
                    Value::Float(q.floor())
                } else {
                    Value::Float(q)
                })
            }
            (Value::Float(a), Value::Int(b)) => {
                if *b == 0 {
                    return Err("division by zero".into());
                }
                let q = a / (*b as f64);
                Ok(if op == "//" {
                    Value::Float(q.floor())
                } else {
                    Value::Float(q)
                })
            }
            other => Err(format!("cannot divide {other:?}")),
        },
        "%" => match (&lv, &rv) {
            (Value::Int(a), Value::Int(b)) => {
                if *b == 0 {
                    return Err("division by zero".into());
                }
                Ok(Value::Int(a % b))
            }
            (Value::Float(a), Value::Float(b)) => {
                if *b == 0.0 {
                    return Err("division by zero".into());
                }
                Ok(Value::Float(a % b))
            }
            other => Err(format!("cannot mod {other:?}")),
        },
        other => Err(format!("unsupported operator {other:?}")),
    }
}

fn dict_str(v: &Value, key: &str) -> String {
    if let Value::Dict(pairs) = v {
        for (k, val) in pairs {
            if let Value::Str(s) = k {
                if s == key {
                    return match val {
                        Value::Str(s) => s.clone(),
                        Value::Int(i) => i.to_string(),
                        Value::Float(f) => f.to_string(),
                        Value::Bool(b) => b.to_string(),
                        _ => String::new(),
                    };
                }
            }
        }
    }
    String::new()
}

// ---------------------------------------------------------------- provider matching

fn domain_match(pattern: &str, host: &str) -> bool {
    let pattern = pattern.trim_end_matches('.').to_ascii_lowercase();
    let host = host.trim_end_matches('.').to_ascii_lowercase();
    if let Some(suffix) = pattern.strip_prefix("+.") {
        return host == suffix || host.ends_with(&format!(".{suffix}"));
    }
    if let Some(rest) = pattern.strip_prefix('.') {
        // Go: plain HasSuffix(host, ".example.com") — the bare domain itself
        // does not match the dot-prefixed form.
        return host.ends_with(&format!(".{rest}"));
    }
    let a: Vec<&str> = pattern.split('.').collect();
    let b: Vec<&str> = host.split('.').collect();
    if a.len() != b.len() {
        return false;
    }
    for (x, y) in a.iter().zip(b.iter()) {
        if *x != "*" && x != y {
            return false;
        }
    }
    true
}

fn network_match(pattern: &str, address: &str) -> bool {
    let ip: std::net::IpAddr = match address.parse() {
        Ok(ip) => ip,
        Err(_) => return false,
    };
    if let Ok(prefix) = pattern.parse::<ipnet::IpNet>() {
        return prefix.contains(&ip);
    }
    if let Ok(pip) = pattern.parse::<std::net::IpAddr>() {
        return pip == ip;
    }
    false
}

impl ProviderSpec {
    pub fn matches(&self, home: &Path, metadata: &Json) -> Result<bool, String> {
        self.matches_values(home, &json_to_value(metadata))
    }

    fn matches_values(&self, home: &Path, metadata: &Value) -> Result<bool, String> {
        let mut values = self.payload.clone();
        if !self.path.is_empty() && self.r#type != "inline" {
            let file = Path::new(&self.path);
            let file = if file.is_absolute() {
                file.to_path_buf()
            } else {
                home.join(&self.path)
            };
            let root = crate::util::canonical_path(home);
            let resolved = crate::util::canonical_path_checked(&file)
                .map_err(|e| format!("rule provider file: {e}"))?;
            if !resolved.starts_with(&root) {
                return Err("rule provider file is outside the core data directory".into());
            }
            let bytes = std::fs::read(&resolved).map_err(|e| e.to_string())?;
            if bytes.len() > 8 << 20 {
                return Err("rule provider file exceeds 8 MiB".into());
            }
            match self.format.to_ascii_lowercase().as_str() {
                "" | "yaml" => {
                    let m = crate::yamlx::decode_mapping_bytes(&bytes)?;
                    let payload = m
                        .get("payload")
                        .and_then(|v| v.as_sequence())
                        .ok_or("provider yaml has no payload list")?;
                    values = payload.iter().map(crate::util::ystr).collect();
                }
                "text" => {
                    values = String::from_utf8_lossy(&bytes)
                        .split('\n')
                        .map(String::from)
                        .collect();
                }
                other => {
                    return Err(format!(
                        "cannot read {other} rule provider in the local script tester"
                    ));
                }
            }
        }
        let host = dict_str(metadata, "host");
        for v in &values {
            let v = v.trim();
            if v.is_empty() || v.starts_with('#') {
                continue;
            }
            match self.behavior.as_str() {
                "domain" => {
                    if domain_match(v, &host) {
                        return Ok(true);
                    }
                }
                "ipcidr" => {
                    if network_match(v, &dict_str(metadata, "dst_ip")) {
                        return Ok(true);
                    }
                }
                "classical" => {
                    let (key, value) = v.split_once(',').unwrap_or((v, ""));
                    let (value, _) = value.split_once(',').unwrap_or((value, ""));
                    let matched = match key.to_ascii_uppercase().as_str() {
                        "DOMAIN" => host.eq_ignore_ascii_case(value),
                        "DOMAIN-SUFFIX" => domain_match(&format!("+.{value}"), &host),
                        "DOMAIN-KEYWORD" => host.to_lowercase().contains(&value.to_lowercase()),
                        "IP-CIDR" | "IP-CIDR6" => {
                            network_match(value, &dict_str(metadata, "dst_ip"))
                        }
                        "SRC-IP-CIDR" => network_match(value, &dict_str(metadata, "src_ip")),
                        "DST-PORT" => value == dict_str(metadata, "dst_port"),
                        "SRC-PORT" => value == dict_str(metadata, "src_port"),
                        "NETWORK" => value.eq_ignore_ascii_case(&dict_str(metadata, "network")),
                        "PROCESS-PATH" => {
                            value.eq_ignore_ascii_case(&dict_str(metadata, "process_path"))
                        }
                        "PROCESS-NAME" => value.eq_ignore_ascii_case(
                            &Path::new(&dict_str(metadata, "process_path").replace('\\', "/"))
                                .file_name()
                                .map(|n| n.to_string_lossy().to_string())
                                .unwrap_or_default(),
                        ),
                        "MATCH" => true,
                        other => return Err(format!("unsupported classical rule {other}")),
                    };
                    if matched {
                        return Ok(true);
                    }
                }
                other => return Err(format!("unknown rule provider behavior {other:?}")),
            }
        }
        Ok(false)
    }
}

fn json_to_value(v: &Json) -> Value {
    match v {
        Json::Null => Value::None,
        Json::Bool(b) => Value::Bool(*b),
        Json::Number(n) => {
            if let Some(i) = n.as_i64() {
                Value::Int(i)
            } else {
                Value::Float(n.as_f64().unwrap_or(0.0))
            }
        }
        Json::String(s) => Value::Str(s.clone()),
        Json::Array(arr) => Value::List(arr.iter().map(json_to_value).collect()),
        Json::Object(obj) => Value::Dict(
            obj.iter()
                .map(|(k, v)| (Value::Str(k.clone()), json_to_value(v)))
                .collect(),
        ),
    }
}

/// Normalize a metadata payload into the dict the evaluator exposes (mirrors Go
/// `metadata()`): numeric type/network codes become their protocol names.
fn normalize_metadata(m: &Json) -> Value {
    let get = |k: &str| -> String {
        match m.get(k) {
            Some(Json::String(s)) => s.clone(),
            Some(Json::Number(n)) => n.to_string(),
            Some(Json::Bool(b)) => b.to_string(),
            _ => String::new(),
        }
    };
    let mut pairs: Vec<(Value, Value)> = Vec::new();
    let mut kind = get("type").to_ascii_lowercase();
    for (code, name) in [
        ("2", "http"),
        ("3", "https"),
        ("4", "socks4"),
        ("5", "socks5"),
        ("6", "redir"),
        ("7", "tproxy"),
        ("8", "tun"),
        ("9", "tunnel"),
    ] {
        if kind == code {
            kind = name.to_string();
        }
    }
    pairs.push((Value::Str("type".into()), Value::Str(kind)));
    let mut network = get("network").to_ascii_lowercase();
    if network == "0" {
        network = "tcp".into();
    } else if network == "1" {
        network = "udp".into();
    }
    pairs.push((Value::Str("network".into()), Value::Str(network)));
    for (old, key) in [
        ("host", "host"),
        ("sourceIP", "src_ip"),
        ("destinationIP", "dst_ip"),
        ("sourcePort", "src_port"),
        ("destinationPort", "dst_port"),
        ("dnsMode", "dns_mode"),
        ("processPath", "process_path"),
        ("specialProxy", "special_proxy"),
    ] {
        pairs.push((Value::Str(key.into()), Value::Str(get(old))));
    }
    let inbound = get("inboundPort").trim().parse::<i64>().unwrap_or(0);
    pairs.push((Value::Str("inbound_port".into()), Value::Int(inbound)));
    Value::Dict(pairs)
}

/// Evaluate a Script Test program. `Ok(ScriptOutcome)` carries the policy name
/// (None means the script did not return a string policy); `Err` is the error
/// message surfaced to the RPC layer.
pub fn evaluate(script: &str, metadata: &Json, env: &ScriptEnv) -> Result<ScriptOutcome, String> {
    if script.len() > MAX_SCRIPT_SIZE {
        return Err("script exceeds 1 MiB".into());
    }
    let metadata_value = normalize_metadata(metadata);
    let (tx, rx) = mpsc::channel::<Result<(Option<String>, Vec<String>), String>>();
    let script = script.to_string();
    let md = metadata_value.clone();
    let env = env.clone();
    std::thread::spawn(move || {
        let _ = tx.send(run_program(&script, &md, &env));
    });
    match rx.recv_timeout(EVAL_TIMEOUT) {
        Ok(Ok((result, logs))) => match result {
            Some(name) if !name.is_empty() => Ok(ScriptOutcome {
                result: Some(name),
                logs,
            }),
            _ => Err("main must return a proxy policy name".into()),
        },
        Ok(Err(e)) => Err(e),
        Err(_) => Err("script test timed out".into()),
    }
}

fn run_program(
    script: &str,
    metadata_value: &Value,
    env: &ScriptEnv,
) -> Result<(Option<String>, Vec<String>), String> {
    let toks = lex(script)?;
    let mut parser = Parser::new(&toks);
    let program = parser.parse_program()?;
    let mut interp = Interp {
        env: vec![HashMap::new()],
        logs: Vec::new(),
        steps: 0,
        depth: 0,
        script_env: env,
        functions: HashMap::new(),
    };
    interp.assign("ctx", Value::Ctx);
    interp.assign("metadata", metadata_value.clone());
    interp.eval_stmts(&program)?;
    let main_def = interp
        .functions
        .get("main")
        .cloned()
        .ok_or_else(|| "define main(ctx, metadata)".to_string())?;
    let ret = interp.call_function(&main_def, vec![Value::Ctx, metadata_value.clone()])?;
    let logs = std::mem::take(&mut interp.logs);
    match ret {
        Value::Str(s) if !s.is_empty() => Ok((Some(s), logs)),
        _ => Ok((None, logs)),
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::json;

    fn env() -> ScriptEnv {
        ScriptEnv::default()
    }

    #[test]
    fn default_policy_script_shape() {
        let src = "def main(ctx, metadata):\n  return \"DIRECT\"\n";
        let out = evaluate(src, &json!({}), &env()).unwrap();
        assert_eq!(out.result.as_deref(), Some("DIRECT"));
        assert!(out.logs.is_empty());
    }

    #[test]
    fn metadata_access_and_conditionals() {
        let src = "def main(ctx, metadata):\n  if metadata[\"network\"] == \"tcp\":\n    return \"DIRECT\"\n  return \"Proxy\"\n";
        let out = evaluate(src, &json!({"network": 0}), &env()).unwrap();
        assert_eq!(out.result.as_deref(), Some("DIRECT"));
        let out = evaluate(src, &json!({"network": 1}), &env()).unwrap();
        assert_eq!(out.result.as_deref(), Some("Proxy"));
    }

    #[test]
    fn ctx_log_and_type_network_mapping() {
        let src =
            "def main(ctx, metadata):\n  ctx.log(metadata[\"network\"])\n  return \"DIRECT\"\n";
        let out = evaluate(src, &json!({"network": 1, "type": 2}), &env()).unwrap();
        assert_eq!(out.logs, vec!["udp"]);
    }

    #[test]
    fn non_string_return_rejected() {
        let err =
            evaluate("def main(ctx, metadata):\n  return 7\n", &json!({}), &env()).unwrap_err();
        assert!(err.contains("policy name"), "{err}");
        let err = evaluate("x = 1\n", &json!({}), &env()).unwrap_err();
        assert!(err.contains("main(ctx, metadata)"), "{err}");
    }

    #[test]
    fn arithmetic_and_strings() {
        let src = "def main(ctx, metadata):\n  ip = \"1.2\" + \".3.4\"\n  if ip == \"1.2.3.4\":\n    return \"A\" + str(1)\n  return \"B\"\n";
        let out = evaluate(src, &json!({}), &env()).unwrap();
        assert_eq!(out.result.as_deref(), Some("A1"));
    }

    #[test]
    fn boolean_logic_and_membership() {
        // "web.test" deliberately avoids the letter 'a'.
        let src = "def main(ctx, metadata):\n  if \"a\" in metadata[\"host\"] and not False:\n    return \"P\"\n  return \"D\"\n";
        let out = evaluate(src, &json!({"host": "alpha.test"}), &env()).unwrap();
        assert_eq!(out.result.as_deref(), Some("P"));
        let out = evaluate(src, &json!({"host": "web.test"}), &env()).unwrap();
        assert_eq!(out.result.as_deref(), Some("D"));
    }

    #[test]
    fn elif_else_chain() {
        let src = "def main(ctx, metadata):\n  r = ctx.geoip(\"127.0.0.1\")\n  if r == \"CN\":\n    return \"DIRECT\"\n  elif r == \"LAN\":\n    return \"LAN\"\n  else:\n    return \"Proxy\"\n";
        let out = evaluate(src, &json!({}), &env()).unwrap();
        assert_eq!(out.result.as_deref(), Some("LAN"));
    }

    #[test]
    fn dict_get_and_len() {
        let src = "def main(ctx, metadata):\n  if metadata.get(\"host\", \"none\") == \"\":\n    return \"D\"\n  return \"P\"\n";
        let out = evaluate(src, &json!({"host": ""}), &env()).unwrap();
        assert_eq!(out.result.as_deref(), Some("D"));
        let out = evaluate(src, &json!({"host": "x"}), &env()).unwrap();
        assert_eq!(out.result.as_deref(), Some("P"));
    }

    #[test]
    fn domain_match_variants() {
        assert!(domain_match("+.example.com", "example.com"));
        assert!(domain_match("+.example.com", "a.example.com"));
        assert!(!domain_match("+.example.com", "notexample.com"));
        assert!(domain_match(".example.com", "sub.example.com"));
        assert!(!domain_match(".example.com", "example.com"));
        assert!(domain_match("*.example.com", "a.example.com"));
        assert!(!domain_match("*.example.com", "a.b.example.com"));
        assert!(domain_match("exact.com", "exact.com"));
    }

    #[test]
    fn network_match_variants() {
        assert!(network_match("10.0.0.0/8", "10.1.2.3"));
        assert!(!network_match("10.0.0.0/8", "11.1.2.3"));
        assert!(network_match("192.0.2.38", "192.0.2.38"));
        assert!(!network_match("bad", "192.0.2.38"));
    }

    #[test]
    fn provider_containment_enforced() {
        let root = std::env::temp_dir().join(format!(
            "cfm-starlark-{}-{}",
            std::process::id(),
            crate::util::now_nanos() % 1_000_000
        ));
        let _ = std::fs::remove_dir_all(&root);
        let home = root.join("home");
        std::fs::create_dir_all(home.join("ruleset")).unwrap();
        std::fs::write(root.join("secret.yaml"), "payload:\n  - example.com\n").unwrap();
        std::fs::write(
            home.join("ruleset").join("ok.yaml"),
            "payload:\n  - example.com\n",
        )
        .unwrap();
        let md = json!({"host": "example.com"});
        let bad = ProviderSpec {
            name: "bad".into(),
            r#type: "file".into(),
            behavior: "domain".into(),
            format: String::new(),
            path: "../secret.yaml".into(),
            payload: Vec::new(),
        };
        assert!(bad.matches(&home, &md).is_err());
        let outside = ProviderSpec {
            name: "outside".into(),
            r#type: "file".into(),
            behavior: "domain".into(),
            format: String::new(),
            path: root.join("secret.yaml").to_string_lossy().to_string(),
            payload: Vec::new(),
        };
        assert!(outside.matches(&home, &md).is_err());
        let ok = ProviderSpec {
            name: "ok".into(),
            r#type: "file".into(),
            behavior: "domain".into(),
            format: String::new(),
            path: "ruleset/ok.yaml".into(),
            payload: Vec::new(),
        };
        assert!(ok.matches(&home, &md).unwrap());
        let _ = std::fs::remove_dir_all(&root);
    }

    #[test]
    fn provider_behaviors() {
        let home = std::env::temp_dir();
        let md = json_to_value(&json!({
            "host": "www.google.com",
            "dst_ip": "1.2.3.4",
            "src_ip": "10.0.0.5",
            "dst_port": "443",
            "src_port": "5000",
            "network": "tcp",
            "process_path": "C:\\Apps\\chrome.exe",
        }));
        let domain = ProviderSpec {
            name: "d".into(),
            r#type: "inline".into(),
            behavior: "domain".into(),
            format: String::new(),
            path: String::new(),
            payload: vec!["+.google.com".into()],
        };
        assert!(domain.matches_values(&home, &md).unwrap());
        let classical = ProviderSpec {
            name: "c".into(),
            r#type: "inline".into(),
            behavior: "classical".into(),
            format: String::new(),
            path: String::new(),
            payload: vec!["PROCESS-NAME,firefox.exe,DIRECT".into()],
        };
        assert!(!classical.matches_values(&home, &md).unwrap());
        let classical2 = ProviderSpec {
            name: "c2".into(),
            r#type: "inline".into(),
            behavior: "classical".into(),
            format: String::new(),
            path: String::new(),
            payload: vec!["PROCESS-NAME,chrome.exe,DIRECT".into()],
        };
        assert!(classical2.matches_values(&home, &md).unwrap());
        let ip = ProviderSpec {
            name: "i".into(),
            r#type: "inline".into(),
            behavior: "ipcidr".into(),
            format: String::new(),
            path: String::new(),
            payload: vec!["1.2.0.0/16".into()],
        };
        assert!(ip.matches_values(&home, &md).unwrap());
    }

    #[test]
    fn text_provider_and_match_call() {
        let root = std::env::temp_dir().join(format!(
            "cfm-starlark-text-{}-{}",
            std::process::id(),
            crate::util::now_nanos() % 1_000_000
        ));
        let _ = std::fs::remove_dir_all(&root);
        let home = root.join("home");
        std::fs::create_dir_all(&home).unwrap();
        std::fs::write(home.join("list.txt"), "# comment\nblocked.test\n").unwrap();
        let env = ScriptEnv {
            home: home.clone(),
            endpoint: String::new(),
            secret: String::new(),
            providers: vec![ProviderSpec {
                name: "block".into(),
                r#type: "file".into(),
                behavior: "domain".into(),
                format: "text".into(),
                path: "list.txt".into(),
                payload: Vec::new(),
            }],
        };
        let src = "def main(ctx, metadata):\n  if ctx.match_provider(\"block\", metadata):\n    return \"REJECT\"\n  return \"DIRECT\"\n";
        let out = evaluate(src, &json!({"host": "blocked.test"}), &env).unwrap();
        assert_eq!(out.result.as_deref(), Some("REJECT"));
        let out = evaluate(src, &json!({"host": "other.test"}), &env).unwrap();
        assert_eq!(out.result.as_deref(), Some("DIRECT"));
        let _ = std::fs::remove_dir_all(&root);
    }

    #[test]
    fn rule_providers_attr_matching() {
        let root = std::env::temp_dir().join(format!(
            "cfm-starlark-attr-{}-{}",
            std::process::id(),
            crate::util::now_nanos() % 1_000_000
        ));
        let _ = std::fs::remove_dir_all(&root);
        let home = root.join("home");
        std::fs::create_dir_all(&home).unwrap();
        std::fs::write(home.join("r.yaml"), "payload:\n  - '+.ads.test'\n").unwrap();
        let env = ScriptEnv {
            home: home.clone(),
            endpoint: String::new(),
            secret: String::new(),
            providers: vec![ProviderSpec {
                name: "ads".into(),
                r#type: "file".into(),
                behavior: "domain".into(),
                format: "yaml".into(),
                path: "r.yaml".into(),
                payload: Vec::new(),
            }],
        };
        let src = "def main(ctx, metadata):\n  p = ctx.rule_providers[\"ads\"]\n  if p.match(metadata):\n    return \"REJECT\"\n  return \"DIRECT\"\n";
        let out = evaluate(src, &json!({"host": "x.ads.test"}), &env).unwrap();
        assert_eq!(out.result.as_deref(), Some("REJECT"));
        let _ = std::fs::remove_dir_all(&root);
    }

    #[test]
    fn recursion_bounded() {
        let src = "def main(ctx, metadata):\n  return main(ctx, metadata)\n";
        let out = evaluate(src, &json!({}), &env()).unwrap_err();
        assert!(
            out.contains("timed out") || out.contains("policy name"),
            "{out}"
        );
    }

    #[test]
    fn unknown_name_errors() {
        let err = evaluate(
            "def main(ctx, metadata):\n  return missing\n",
            &json!({}),
            &env(),
        )
        .unwrap_err();
        assert!(err.contains("not defined"), "{err}");
    }

    #[test]
    fn syntax_errors() {
        assert!(evaluate("def main(ctx, metadata)\n  return 1\n", &json!({}), &env()).is_err());
        assert!(evaluate(
            "def main(ctx, metadata):\nreturn \"x\"\n",
            &json!({}),
            &env()
        )
        .is_err());
        assert!(evaluate(
            "def main(ctx, metadata):\n  if True:\n  return 1\n",
            &json!({}),
            &env()
        )
        .is_err());
    }

    #[test]
    fn metadata_normalization() {
        let md = normalize_metadata(&json!({"type": 8, "network": 0, "host": "x"}));
        assert_eq!(dict_str(&md, "type"), "tun");
        assert_eq!(dict_str(&md, "network"), "tcp");
        let md = normalize_metadata(&json!({"type": 5, "network": 1}));
        assert_eq!(dict_str(&md, "type"), "socks5");
        assert_eq!(dict_str(&md, "network"), "udp");
    }
}
