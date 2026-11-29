#!/usr/bin/env bash
# The quality gates, in the order CI runs them. Needs Rust and Postgres 18 on PATH (`mise install`) and no
# Docker or internet; the document validators run when `uvx` and `node` with @asyncapi/parser are available.
set -euo pipefail
cd "$(dirname "$0")/.."

cargo fmt --check
cargo clippy --all-targets --all-features -- -D warnings
cargo build --locked
cargo test --locked

# Served documents: validated when the tools exist (the acceptance suite always validates them).
base=http://localhost:8080
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
MATARA_BASE_URL=$base cargo run --locked -q -- openapi >"$tmp/openapi.json"
MATARA_BASE_URL=$base cargo run --locked -q -- asyncapi >"$tmp/asyncapi.json"
if command -v uvx >/dev/null 2>&1; then
  uvx openapi-spec-validator "$tmp/openapi.json"
else
  echo "skipped: openapi-spec-validator (uvx not found)"
fi
if command -v node >/dev/null 2>&1 && [ ! -d scripts/node_modules/@asyncapi/parser ] && command -v npm >/dev/null 2>&1; then
  npm install --prefix scripts --no-audit --no-fund --silent || true
fi
if command -v node >/dev/null 2>&1 && [ -d scripts/node_modules/@asyncapi/parser ]; then
  node scripts/validate-asyncapi.mjs "$tmp/asyncapi.json"
else
  echo "skipped: @asyncapi/parser (run 'npm install' in scripts/ to enable)"
fi

# The embedded asset bundle must be what assets/src builds (SPEC §7.4); `cargo build` itself never runs npm.
if command -v node >/dev/null 2>&1 && [ -d assets/node_modules/lightningcss ]; then
  (cd assets && npm run --silent check)
else
  echo "skipped: assets/dist check (run 'npm ci' in assets/ to enable)"
fi
