//! A small JSON reader and writer for the tests. The crate has none, and may
//! not depend on one.
// Each test file uses part of it.
#![allow(dead_code)]
use std::collections::BTreeMap;
use std::fmt::Write;

#[derive(Clone, Debug)]
pub enum Value {
    Null,
    Bool(bool),
    /// As written, so that large integers are not rounded.
    Number(String),
    String(String),
    Array(Vec<Value>),
    Object(BTreeMap<String, Value>),
}

/// Equal as parsed JSON: key order does not matter, array order does. An
/// integer never equals a number with a fraction or exponent.
impl PartialEq for Value {
    fn eq(&self, other: &Value) -> bool {
        fn is_float(text: &str) -> bool {
            text.contains(['.', 'e', 'E'])
        }
        match (self, other) {
            (Value::Null, Value::Null) => true,
            (Value::Bool(a), Value::Bool(b)) => a == b,
            (Value::Number(a), Value::Number(b)) if is_float(a) && is_float(b) => {
                a.parse::<f64>().unwrap() == b.parse::<f64>().unwrap()
            }
            (Value::Number(a), Value::Number(b)) => a == b,
            (Value::String(a), Value::String(b)) => a == b,
            (Value::Array(a), Value::Array(b)) => a == b,
            (Value::Object(a), Value::Object(b)) => a == b,
            _ => false,
        }
    }
}

impl Value {
    pub fn get(&self, key: &str) -> Option<&Value> {
        match self {
            Value::Object(members) => members.get(key),
            _ => None,
        }
    }

    pub fn str(&self) -> &str {
        match self {
            Value::String(text) => text,
            other => panic!("not a string: {other:?}"),
        }
    }

    pub fn array(&self) -> &[Value] {
        match self {
            Value::Array(items) => items,
            other => panic!("not an array: {other:?}"),
        }
    }

    pub fn to_json(&self) -> String {
        match self {
            Value::Null => "null".into(),
            Value::Bool(b) => b.to_string(),
            Value::Number(text) => text.clone(),
            Value::String(text) => quote(text),
            Value::Array(items) => {
                let items: Vec<_> = items.iter().map(Value::to_json).collect();
                format!("[{}]", items.join(","))
            }
            Value::Object(members) => {
                let members: Vec<_> = members
                    .iter()
                    .map(|(key, value)| format!("{}:{}", quote(key), value.to_json()))
                    .collect();
                format!("{{{}}}", members.join(","))
            }
        }
    }
}

fn quote(text: &str) -> String {
    let mut out = String::from("\"");
    for c in text.chars() {
        match c {
            '"' | '\\' => write!(out, "\\{c}").unwrap(),
            c if c < ' ' => write!(out, "\\u{:04x}", c as u32).unwrap(),
            c => out.push(c),
        }
    }
    out + "\""
}

/// Panics on text that is not one JSON value.
pub fn parse(text: &str) -> Value {
    let mut parser = Parser { text, at: 0 };
    let value = parser.value();
    parser.space();
    assert_eq!(parser.at, text.len(), "text after the value");
    value
}

struct Parser<'a> {
    text: &'a str,
    at: usize,
}

impl Parser<'_> {
    fn rest(&self) -> &str {
        &self.text[self.at..]
    }

    fn space(&mut self) {
        let rest = self.rest().trim_start_matches([' ', '\t', '\r', '\n']);
        self.at = self.text.len() - rest.len();
    }

    fn eat(&mut self, token: &str) -> bool {
        self.space();
        let found = self.rest().starts_with(token);
        if found {
            self.at += token.len();
        }
        found
    }

    fn expect(&mut self, token: &str) {
        assert!(self.eat(token), "expected {token} at byte {}", self.at);
    }

    fn value(&mut self) -> Value {
        if self.eat("null") {
            Value::Null
        } else if self.eat("true") {
            Value::Bool(true)
        } else if self.eat("false") {
            Value::Bool(false)
        } else if self.eat("\"") {
            Value::String(self.string())
        } else if self.eat("[") {
            let mut items = Vec::new();
            if !self.eat("]") {
                loop {
                    items.push(self.value());
                    if !self.eat(",") {
                        break;
                    }
                }
                self.expect("]");
            }
            Value::Array(items)
        } else if self.eat("{") {
            let mut members = BTreeMap::new();
            if !self.eat("}") {
                loop {
                    self.expect("\"");
                    let key = self.string();
                    self.expect(":");
                    members.insert(key, self.value());
                    if !self.eat(",") {
                        break;
                    }
                }
                self.expect("}");
            }
            Value::Object(members)
        } else {
            let length = self
                .rest()
                .find(|c: char| !"+-.eE0123456789".contains(c))
                .unwrap_or(self.rest().len());
            let number = self.rest()[..length].to_owned();
            assert!(
                number.parse::<f64>().is_ok(),
                "bad value at byte {}",
                self.at
            );
            self.at += length;
            Value::Number(number)
        }
    }

    /// The rest of a string whose opening quote has been read.
    fn string(&mut self) -> String {
        let mut out = String::new();
        loop {
            match self.next() {
                '"' => return out,
                '\\' => match self.next() {
                    'b' => out.push('\u{8}'),
                    'f' => out.push('\u{c}'),
                    'n' => out.push('\n'),
                    'r' => out.push('\r'),
                    't' => out.push('\t'),
                    'u' => out.push(self.escaped()),
                    c => out.push(c),
                },
                c => out.push(c),
            }
        }
    }

    fn next(&mut self) -> char {
        let c = self.rest().chars().next().expect("unterminated string");
        self.at += c.len_utf8();
        c
    }

    fn hex(&mut self) -> u32 {
        let digits = self.rest()[..4].to_owned();
        self.at += 4;
        u32::from_str_radix(&digits, 16).expect("bad \\u escape")
    }

    fn escaped(&mut self) -> char {
        let mut code = self.hex();
        if (0xd800..0xdc00).contains(&code) {
            assert!(self.rest().starts_with("\\u"), "half a surrogate pair");
            self.at += 2;
            code = 0x10000 + ((code - 0xd800) << 10) + (self.hex() - 0xdc00);
        }
        char::from_u32(code).expect("bad code point")
    }
}
