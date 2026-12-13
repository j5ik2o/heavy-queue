//! The JSON of a ticket file: one flat object. Values keep their source text, so a ticket can
//! be written back with the keys and numbers as its owner wrote them.

#[derive(Clone, Debug, PartialEq)]
pub enum Value {
    Null,
    Bool(bool),
    /// A number and its text; `integer` is true when the text has no fraction or exponent.
    Number {
        value: f64,
        integer: bool,
        text: String,
    },
    Str(String),
    /// An array or object: kept as text, never read.
    Other(String),
}

impl Value {
    fn text(&self) -> String {
        match self {
            Value::Null => "null".into(),
            Value::Bool(b) => b.to_string(),
            Value::Number { text, .. } => text.clone(),
            Value::Str(s) => quote(s),
            Value::Other(text) => text.clone(),
        }
    }
}

pub type Object = Vec<(String, Value)>;

pub fn get<'a>(object: &'a Object, key: &str) -> Option<&'a Value> {
    object.iter().find(|(k, _)| k == key).map(|(_, v)| v)
}

/// `json.dumps` with its default separators.
pub fn dump(object: &Object) -> String {
    let fields: Vec<String> = object
        .iter()
        .map(|(k, v)| format!("{}: {}", quote(k), v.text()))
        .collect();
    format!("{{{}}}", fields.join(", "))
}

fn quote(s: &str) -> String {
    let mut out = String::from("\"");
    for c in s.chars() {
        match c {
            '"' => out.push_str("\\\""),
            '\\' => out.push_str("\\\\"),
            '\n' => out.push_str("\\n"),
            '\r' => out.push_str("\\r"),
            '\t' => out.push_str("\\t"),
            c if (c as u32) < 0x20 || (c as u32) > 0x7e => {
                let mut units = [0u16; 2];
                for unit in c.encode_utf16(&mut units) {
                    out.push_str(&format!("\\u{unit:04x}"));
                }
            }
            c => out.push(c),
        }
    }
    out.push('"');
    out
}

/// Parse a JSON object; None for anything else or broken text.
pub fn parse_object(text: &str) -> Option<Object> {
    let mut p = Parser {
        s: text.as_bytes(),
        at: 0,
    };
    p.space();
    let object = p.object()?;
    p.space();
    (p.at == p.s.len()).then_some(object)
}

struct Parser<'a> {
    s: &'a [u8],
    at: usize,
}

impl Parser<'_> {
    fn space(&mut self) {
        while self.at < self.s.len() && matches!(self.s[self.at], b' ' | b'\t' | b'\n' | b'\r') {
            self.at += 1;
        }
    }

    fn eat(&mut self, byte: u8) -> Option<()> {
        self.space();
        (self.s.get(self.at) == Some(&byte)).then(|| self.at += 1)
    }

    fn object(&mut self) -> Option<Object> {
        self.eat(b'{')?;
        let mut fields = Object::new();
        if self.eat(b'}').is_some() {
            return Some(fields);
        }
        loop {
            self.space();
            let key = self.string()?;
            self.eat(b':')?;
            let value = self.value()?;
            // Python keeps the last of repeated keys.
            fields.retain(|(k, _)| *k != key);
            fields.push((key, value));
            if self.eat(b',').is_some() {
                continue;
            }
            self.eat(b'}')?;
            return Some(fields);
        }
    }

    fn value(&mut self) -> Option<Value> {
        self.space();
        let rest = &self.s[self.at..];
        for (word, value) in [
            ("null", Value::Null),
            ("true", Value::Bool(true)),
            ("false", Value::Bool(false)),
        ] {
            if rest.starts_with(word.as_bytes()) {
                self.at += word.len();
                return Some(value);
            }
        }
        match *rest.first()? {
            b'"' => self.string().map(Value::Str),
            b'[' | b'{' => self.nested(),
            _ => self.number(),
        }
    }

    fn nested(&mut self) -> Option<Value> {
        let start = self.at;
        let mut depth = 0usize;
        while self.at < self.s.len() {
            match self.s[self.at] {
                b'"' => {
                    self.string()?;
                    continue;
                }
                b'[' | b'{' => depth += 1,
                b']' | b'}' => {
                    depth -= 1;
                    if depth == 0 {
                        self.at += 1;
                        return Some(Value::Other(
                            String::from_utf8_lossy(&self.s[start..self.at]).into(),
                        ));
                    }
                }
                _ => {}
            }
            self.at += 1;
        }
        None
    }

    fn number(&mut self) -> Option<Value> {
        let start = self.at;
        while self.at < self.s.len()
            && matches!(
                self.s[self.at],
                b'-' | b'+' | b'.' | b'e' | b'E' | b'0'..=b'9'
            )
        {
            self.at += 1;
        }
        let text = std::str::from_utf8(&self.s[start..self.at]).ok()?;
        let value: f64 = text.parse().ok()?;
        let integer = !text.contains(['.', 'e', 'E']);
        Some(Value::Number {
            value,
            integer,
            text: text.into(),
        })
    }

    fn string(&mut self) -> Option<String> {
        if self.s.get(self.at) != Some(&b'"') {
            return None;
        }
        self.at += 1;
        let mut units: Vec<u16> = Vec::new();
        let mut out = String::new();
        let flush = |units: &mut Vec<u16>, out: &mut String| {
            out.push_str(&String::from_utf16_lossy(units));
            units.clear();
        };
        loop {
            let byte = *self.s.get(self.at)?;
            self.at += 1;
            match byte {
                b'"' => {
                    flush(&mut units, &mut out);
                    return Some(out);
                }
                b'\\' => {
                    let escape = *self.s.get(self.at)?;
                    self.at += 1;
                    if escape == b'u' {
                        let hex = std::str::from_utf8(self.s.get(self.at..self.at + 4)?).ok()?;
                        units.push(u16::from_str_radix(hex, 16).ok()?);
                        self.at += 4;
                        continue;
                    }
                    flush(&mut units, &mut out);
                    out.push(match escape {
                        b'n' => '\n',
                        b't' => '\t',
                        b'r' => '\r',
                        b'b' => '\u{8}',
                        b'f' => '\u{c}',
                        other => other as char,
                    });
                }
                _ => {
                    flush(&mut units, &mut out);
                    let start = self.at - 1;
                    let width = match byte {
                        0x00..=0x7f => 1,
                        0xc0..=0xdf => 2,
                        0xe0..=0xef => 3,
                        _ => 4,
                    };
                    out.push_str(std::str::from_utf8(self.s.get(start..start + width)?).ok()?);
                    self.at = start + width;
                }
            }
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn a_ticket_reads_and_dumps_as_python_wrote_it() {
        let text = r#"{"pid": 95218, "worktree": "/w/h\u00e9", "enqueued": 1796559621.586587, "exclusive": false, "requested": null, "repo": "example/alpha", "priority": null, "ages": true}"#;
        let object = parse_object(text).unwrap();
        assert_eq!(
            get(&object, "worktree"),
            Some(&Value::Str("/w/h\u{e9}".into()))
        );
        assert_eq!(dump(&object), text);
    }

    #[test]
    fn broken_text_is_not_a_ticket() {
        assert_eq!(parse_object(r#"{"pid": 1"#), None);
        assert_eq!(parse_object(r#"[1]"#), None);
        assert!(parse_object("{\"pid\": 1}   ").is_some());
    }
}
