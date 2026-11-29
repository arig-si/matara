// Builds assets/dist from assets/src: CSS minified with lightningcss, JS copied, names hashed by content,
// manifest.json maps logical -> hashed names. `--check` fails when dist/ differs from what src/ builds.
import { createHash } from "node:crypto";
import { readFileSync, writeFileSync, readdirSync, rmSync, mkdirSync, existsSync } from "node:fs";
import { dirname, extname, basename, join } from "node:path";
import { fileURLToPath } from "node:url";
import { transform } from "lightningcss";

const root = dirname(fileURLToPath(import.meta.url));
const src = join(root, "src");
const dist = join(root, "dist");
const check = process.argv.includes("--check");

const out = new Map();
for (const file of readdirSync(src).sort()) {
  let body = readFileSync(join(src, file));
  if (extname(file) === ".css") {
    body = transform({ filename: file, code: body, minify: true }).code;
  }
  const hash = createHash("sha256").update(body).digest("hex").slice(0, 12);
  const ext = extname(file);
  out.set(file, { name: `${basename(file, ext)}.${hash}${ext}`, body });
}
const manifest = JSON.stringify(Object.fromEntries([...out].map(([k, v]) => [k, v.name])), null, 2) + "\n";

if (check) {
  const bad = [];
  if (!existsSync(join(dist, "manifest.json")) || readFileSync(join(dist, "manifest.json"), "utf8") !== manifest) bad.push("manifest.json");
  for (const { name, body } of out.values()) {
    if (!existsSync(join(dist, name)) || !readFileSync(join(dist, name)).equals(body)) bad.push(name);
  }
  if (bad.length) { console.error("assets/dist is stale: " + bad.join(", ")); process.exit(1); }
} else {
  rmSync(dist, { recursive: true, force: true });
  mkdirSync(dist, { recursive: true });
  for (const { name, body } of out.values()) writeFileSync(join(dist, name), body);
  writeFileSync(join(dist, "manifest.json"), manifest);
}
