//! Runs core/tests/conformance/ through the crate.
//! See book/src/reference/conformance.md.
#[path = "support/json.rs"]
mod json;

use json::Value;
use std::fs;
use std::path::PathBuf;

fn suite() -> PathBuf {
    PathBuf::from(env!("CARGO_MANIFEST_DIR")).join("../../core/tests/conformance")
}

fn matches(want: &Value, got: &Value) -> bool {
    match (want, got) {
        (Value::String(want), got) if want == "{{since}}" => matches!(got, Value::String(_)),
        (Value::Object(want), Value::Object(got)) => {
            want.len() == got.len()
                && want
                    .iter()
                    .all(|(key, want)| got.get(key).is_some_and(|got| matches(want, got)))
        }
        (Value::Array(want), Value::Array(got)) => {
            want.len() == got.len() && want.iter().zip(got).all(|(want, got)| matches(want, got))
        }
        _ => want == got,
    }
}

/// Puts `{{structured}}` in place of a text block that says the same as
/// `structuredContent`.
fn normalise(response: &mut Value) {
    let Value::Object(response) = response else {
        return;
    };
    let Some(Value::Object(result)) = response.get_mut("result") else {
        return;
    };
    let Some(structured) = result.get("structuredContent").cloned() else {
        return;
    };
    let Some(Value::Array(content)) = result.get_mut("content") else {
        return;
    };
    if let Some(Value::Object(block)) = content.first_mut() {
        if block
            .get("text")
            .is_some_and(|text| json::parse(text.str()) == structured)
        {
            block.insert("text".into(), Value::String("{{structured}}".into()));
        }
    }
}

#[test]
fn every_case_passes() {
    let mut paths: Vec<_> = fs::read_dir(suite().join("cases"))
        .expect("the conformance cases")
        .map(|entry| entry.unwrap().path())
        .filter(|path| path.extension().is_some_and(|e| e == "json"))
        .collect();
    paths.sort();
    assert!(!paths.is_empty(), "no cases found");

    let mut steps = 0;
    for path in &paths {
        let text = fs::read_to_string(path)
            .unwrap()
            .replace("{{comb_version}}", comb::version());
        let case = json::parse(&text);
        let name = path.file_name().unwrap().to_string_lossy();
        let store = comb::Store::open(&case.get("config").unwrap().to_json())
            .unwrap_or_else(|error| panic!("{name}: {error}"));
        for (number, step) in case.get("steps").unwrap().array().iter().enumerate() {
            let out = store
                .handle(&step.get("request").unwrap().to_json())
                .unwrap_or_else(|error| panic!("{name} step {}: {error}", number + 1));
            let mut got = out.as_deref().map_or(Value::Null, json::parse);
            normalise(&mut got);
            assert!(
                matches(step.get("response").unwrap(), &got),
                "{name} step {}: {}",
                number + 1,
                out.as_deref()
                    .unwrap_or("")
                    .chars()
                    .take(2000)
                    .collect::<String>()
            );
            steps += 1;
        }
    }
    println!("{} cases, {steps} steps", paths.len());
}

#[test]
fn list_tools_gives_the_tools_of_the_suite() {
    for (file, read_only) in [("tools.json", false), ("tools.read_only.json", true)] {
        let store = comb::Store::open(&format!(
            r#"{{"backend":"memory","notes":[],"read_only":{read_only}}}"#
        ))
        .unwrap();
        let want = json::parse(&fs::read_to_string(suite().join(file)).unwrap());
        let want = want.get("tools").unwrap_or(&want);
        assert_eq!(&json::parse(&store.list_tools().unwrap()), want, "{file}");
    }
}
