//! Decides which libcomb to link. The first of these that applies wins:
//!
//! 1. `COMB_LIB_DIR`: the library in that directory; `COMB_LINK` picks `static`
//!    (the default) or `dylib`.
//! 2. The `system` feature: `-lcomb`, wherever the linker finds it.
//! 3. The static library in `prebuilt/<zig-target>/`, inside the crate.
use std::env;
use std::path::{Path, PathBuf};
use std::process::exit;

/// Rust target triples and the Zig targets of scripts/targets.sh.
const TARGETS: &[(&str, &str)] = &[
    ("x86_64-unknown-linux-gnu", "x86_64-linux-gnu"),
    ("aarch64-unknown-linux-gnu", "aarch64-linux-gnu"),
    ("x86_64-unknown-linux-musl", "x86_64-linux-musl"),
    ("aarch64-unknown-linux-musl", "aarch64-linux-musl"),
    ("x86_64-apple-darwin", "x86_64-macos"),
    ("aarch64-apple-darwin", "aarch64-macos"),
    ("x86_64-pc-windows-gnu", "x86_64-windows-gnu"),
    ("x86_64-pc-windows-gnullvm", "x86_64-windows-gnu"),
    ("aarch64-pc-windows-gnullvm", "aarch64-windows-gnu"),
    ("aarch64-apple-ios", "aarch64-ios"),
    ("aarch64-apple-ios-sim", "aarch64-ios-simulator"),
    ("aarch64-linux-android", "aarch64-linux-android"),
    ("x86_64-linux-android", "x86_64-linux-android"),
];

const OTHER_WAYS: &str = "Either set COMB_LIB_DIR to a directory holding libcomb for this target \
     (COMB_LINK=static|dylib), or enable the `system` feature to link an installed libcomb.";

fn main() {
    println!("cargo:rerun-if-changed=build.rs");
    println!("cargo:rerun-if-env-changed=COMB_LIB_DIR");
    println!("cargo:rerun-if-env-changed=COMB_LINK");

    // docs.rs builds documentation only, which links nothing.
    if env::var_os("DOCS_RS").is_some() {
        linked_from("nothing");
    } else if let Some(dir) = env::var_os("COMB_LIB_DIR") {
        from_directory(Path::new(&dir));
    } else if env::var_os("CARGO_FEATURE_SYSTEM").is_some() {
        println!("cargo:rustc-link-lib=comb");
        linked_from("the system libcomb");
    } else {
        prebuilt();
    }
}

fn from_directory(dir: &Path) {
    // A relative path would start at this crate, not where cargo was run.
    if !dir.is_absolute() {
        fail(&format!(
            "COMB_LIB_DIR must be an absolute path, not {}",
            dir.display()
        ));
    }
    match env::var("COMB_LINK").as_deref() {
        Err(env::VarError::NotPresent) | Ok("static") => link_static(dir),
        Ok("dylib") => {
            let name = match target_var("OS").as_str() {
                "macos" | "ios" => "libcomb.dylib",
                // The import library of comb.dll.
                "windows" => "comb.lib",
                _ => "libcomb.so",
            };
            let file = existing(dir, name);
            search(dir);
            println!("cargo:rustc-link-lib=dylib=comb");
            linked_from(&file.display().to_string());
        }
        _ => fail("COMB_LINK must be `static` or `dylib`"),
    }
}

fn prebuilt() {
    let target = env::var("TARGET").expect("cargo sets TARGET");
    let Some((_, zig)) = TARGETS.iter().find(|(rust, _)| *rust == target) else {
        fail(&format!(
            "libcomb has no prebuilt library for the target {target}. {OTHER_WAYS}"
        ));
    };
    let manifest = env::var_os("CARGO_MANIFEST_DIR").expect("cargo sets CARGO_MANIFEST_DIR");
    let dir = Path::new(&manifest).join("prebuilt").join(zig);
    if !dir.is_dir() {
        fail(&format!(
            "this copy of the crate has no prebuilt library for {target} ({}). \
             In the repository, run scripts/wrappers/rust/build.sh {zig}. {OTHER_WAYS}",
            dir.display()
        ));
    }
    link_static(&dir);
}

fn link_static(dir: &Path) {
    let windows = target_var("OS") == "windows";
    let name = if windows {
        "comb_static.lib"
    } else {
        "libcomb.a"
    };
    let file = existing(dir, name);
    // Some linkers, Apple's among them, take a shared library over a static one
    // in the same directory, so give the linker a directory with only this.
    let out = PathBuf::from(env::var_os("OUT_DIR").expect("cargo sets OUT_DIR"));
    if let Err(error) = std::fs::copy(&file, out.join(name)) {
        fail(&format!("cannot copy {}: {error}", file.display()));
    }
    search(&out);
    if windows {
        println!("cargo:rustc-link-lib=static:+verbatim={name}");
        println!("cargo:rustc-link-lib=dylib=ntdll");
        println!("cargo:rustc-link-lib=dylib=kernel32");
    } else {
        println!("cargo:rustc-link-lib=static=comb");
    }
    linked_from(&file.display().to_string());
}

fn existing(dir: &Path, name: &str) -> PathBuf {
    let file = dir.join(name);
    if !file.is_file() {
        fail(&format!("{} does not exist", file.display()));
    }
    println!("cargo:rerun-if-changed={}", file.display());
    file
}

fn search(dir: &Path) {
    println!("cargo:rustc-link-search=native={}", dir.display());
}

/// Named in the error for an ABI mismatch.
fn linked_from(library: &str) {
    println!("cargo:rustc-env=COMB_LIBRARY={library}");
}

fn target_var(name: &str) -> String {
    env::var(format!("CARGO_CFG_TARGET_{name}")).unwrap_or_default()
}

fn fail(message: &str) -> ! {
    eprintln!("error: {message}");
    exit(1);
}
