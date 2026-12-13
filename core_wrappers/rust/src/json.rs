//! Just enough JSON for `list_tools` and `call_tool`: finding where a value
//! ends. It does not validate; the core does that.

/// The JSON text of a string.
pub(crate) fn quote(text: &str) -> String {
    let mut out = String::from("\"");
    for c in text.chars() {
        match c {
            '"' => out.push_str("\\\""),
            '\\' => out.push_str("\\\\"),
            c if c < ' ' => out.push_str(&format!("\\u{:04x}", c as u32)),
            c => out.push(c),
        }
    }
    out.push('"');
    out
}

/// `text` without the surrounding white space, if it is one object: its first
/// brace closes at its last byte. Such text cannot add members to the message
/// it is put into.
pub(crate) fn object(text: &str) -> Option<&str> {
    let text = trim(text);
    let whole = text.starts_with('{') && text.ends_with('}') && value_len(text) == Some(text.len());
    whole.then_some(text)
}

/// The text of the value of `name` in the object `text`.
pub(crate) fn member<'a>(text: &'a str, name: &str) -> Option<&'a str> {
    let wanted = quote(name);
    let mut rest = trim(text).strip_prefix('{')?;
    loop {
        rest = trim(rest);
        let (key, after) = rest.split_at(value_len(rest)?);
        rest = trim(trim(after).strip_prefix(':')?);
        let (value, after) = rest.split_at(value_len(rest)?);
        if trim(key) == wanted {
            return Some(trim(value));
        }
        rest = trim(after).strip_prefix(',')?;
    }
}

fn trim(text: &str) -> &str {
    text.trim_matches([' ', '\t', '\r', '\n'])
}

/// The length of the value that `text` starts with.
fn value_len(text: &str) -> Option<usize> {
    let (mut depth, mut in_string, mut escaped) = (0usize, false, false);
    for (at, byte) in text.bytes().enumerate() {
        if in_string {
            match byte {
                _ if escaped => escaped = false,
                b'\\' => escaped = true,
                b'"' => {
                    in_string = false;
                    if depth == 0 {
                        return Some(at + 1);
                    }
                }
                _ => {}
            }
            continue;
        }
        match byte {
            b'"' => in_string = true,
            b'{' | b'[' => depth += 1,
            // The end of a number or literal.
            b'}' | b']' | b',' | b':' if depth == 0 => return Some(at),
            b'}' | b']' => {
                depth -= 1;
                if depth == 0 {
                    return Some(at + 1);
                }
            }
            _ => {}
        }
    }
    (depth == 0 && !in_string && !text.is_empty()).then_some(text.len())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn finds_members_in_any_order() {
        let text = r#" {"a": "}\"]", "b" : [1, {"c": 2}], "d":-1.5e3 , "e":null} "#;
        assert_eq!(member(text, "a"), Some(r#""}\"]""#));
        assert_eq!(member(text, "b"), Some(r#"[1, {"c": 2}]"#));
        assert_eq!(member(text, "d"), Some("-1.5e3"));
        assert_eq!(member(text, "e"), Some("null"));
        assert_eq!(member(text, "c"), None);
        assert_eq!(member("{}", "a"), None);
    }

    #[test]
    fn only_one_whole_object_is_an_object() {
        assert_eq!(object(" {\"a\":\"}\"}\n"), Some("{\"a\":\"}\"}"));
        assert_eq!(object("{}"), Some("{}"));
        for text in [
            "",
            "1",
            "[]",
            "{",
            "{\"a\":\"}",
            "{}}",
            "{]",
            "{},\"name\":\"delete_note\"",
            "{},\"name\":\"delete_note\",\"x\":{}",
        ] {
            assert_eq!(object(text), None, "{text}");
        }
    }

    #[test]
    fn quotes_what_must_be_escaped() {
        assert_eq!(quote("a\"b\\c\n\u{1}é"), "\"a\\\"b\\\\c\\u000a\\u0001é\"");
    }
}
