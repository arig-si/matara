//! `matara serve` (default), `matara openapi`, `matara asyncapi`, `matara owner-token`.

use std::process::ExitCode;

/// `MATARA_BASE_URL`, validated like `serve` does; the documents need it for their server entry.
fn base_url() -> Result<String, String> {
    let v = std::env::var("MATARA_BASE_URL")
        .ok()
        .filter(|v| !v.is_empty())
        .ok_or("MATARA_BASE_URL: is required")?;
    matara::config::parse_base_url(&v).map_err(|why| format!("MATARA_BASE_URL: {why}"))
}

#[tokio::main]
async fn main() -> ExitCode {
    let args: Vec<String> = std::env::args().skip(1).collect();
    match args.first().map(String::as_str) {
        None | Some("serve") => match matara::boot::serve().await {
            Ok(()) => ExitCode::SUCCESS,
            Err(e) => {
                eprintln!("matara: {e}");
                ExitCode::FAILURE
            }
        },
        Some(cmd @ ("openapi" | "asyncapi")) => match base_url() {
            Ok(base) if cmd == "openapi" => print_json(&matara::http::openapi::document(&base)),
            Ok(base) => print_json(&matara::http::asyncapi::document(&base)),
            Err(e) => {
                eprintln!("matara: {e}");
                ExitCode::from(2)
            }
        },
        Some("owner-token") => match owner_token_args(&args[1..]) {
            Ok((name, replace)) => match matara::boot::owner_token(&name, replace).await {
                Ok(v) => print_json(&v),
                Err(e) => {
                    eprintln!("matara: {e}");
                    ExitCode::FAILURE
                }
            },
            Err(e) => {
                eprintln!("matara: {e}");
                ExitCode::from(2)
            }
        },
        Some(other) => {
            eprintln!(
                "matara: unknown command `{other}`; use `serve`, `openapi`, `asyncapi` or `owner-token`"
            );
            ExitCode::from(2)
        }
    }
}

/// `--name <name>` (required) and `--replace`.
fn owner_token_args(args: &[String]) -> Result<(String, bool), String> {
    const USAGE: &str = "usage: matara owner-token --name <name> [--replace]";
    let (mut name, mut replace) = (None, false);
    let mut it = args.iter();
    while let Some(a) = it.next() {
        match a.as_str() {
            "--name" => name = Some(it.next().ok_or(USAGE)?.clone()),
            "--replace" => replace = true,
            _ => return Err(format!("unknown argument `{a}`; {USAGE}")),
        }
    }
    Ok((name.ok_or(USAGE)?, replace))
}

fn print_json(v: &serde_json::Value) -> ExitCode {
    match serde_json::to_string_pretty(v) {
        Ok(s) => {
            println!("{s}");
            ExitCode::SUCCESS
        }
        Err(e) => {
            eprintln!("matara: {e}");
            ExitCode::FAILURE
        }
    }
}
