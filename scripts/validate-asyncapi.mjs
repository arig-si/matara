// Usage: node validate-asyncapi.mjs <file>. Exit 1 when @asyncapi/parser reports an error.
import { Parser } from '@asyncapi/parser';
import fs from 'node:fs';

const { document, diagnostics } = await new Parser().parse(fs.readFileSync(process.argv[2], 'utf8'));
const errors = diagnostics.filter((d) => d.severity === 0);
if (!document || errors.length) {
  console.error('AsyncAPI document is not valid:', JSON.stringify(errors, null, 2));
  process.exit(1);
}
console.log(`asyncapi ${document.version()}: ok`);
