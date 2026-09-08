// Generates src/trace/types.gen.ts from chassis_telemetry/trace.schema.json.
// "Two languages, one contract, one generator": the Dart side owns the
// schema; the viewer's types are derived, never hand-written.
//
//   node scripts/gen-types.mjs          # write
//   node scripts/gen-types.mjs --check  # exit 1 if the file is stale (CI)
import { compile } from 'json-schema-to-typescript'
import { readFileSync, writeFileSync } from 'node:fs'
import { dirname, resolve } from 'node:path'
import { fileURLToPath } from 'node:url'

const here = dirname(fileURLToPath(import.meta.url))
const schemaPath = resolve(here, '../../chassis_telemetry/trace.schema.json')
const outPath = resolve(here, '../src/trace/types.gen.ts')

const schema = JSON.parse(readFileSync(schemaPath, 'utf8'))
const banner = `/* eslint-disable */
// GENERATED from chassis_telemetry/trace.schema.json — do not edit.
// Regenerate with \`npm run gen:types\`.
`
let ts = await compile(schema, 'TraceDocument', {
  bannerComment: banner,
  additionalProperties: false,
  strictIndexSignatures: false,
  style: { semi: false, singleQuote: true, printWidth: 100 },
})

// `ValueObject` mixes optional named members with an index signature; TS
// requires the index type to admit `undefined` for that to type-check.
ts = ts.replace(/(export interface ValueObject \{[\s\S]*?)\[k: string\]: Value\n\}/, '$1[k: string]: Value | undefined\n}')

if (process.argv.includes('--check')) {
  const current = readFileSync(outPath, 'utf8')
  if (current !== ts) {
    console.error('src/trace/types.gen.ts is stale — run `npm run gen:types`')
    process.exit(1)
  }
  console.log('types.gen.ts is up to date')
} else {
  writeFileSync(outPath, ts)
  console.log(`wrote ${outPath}`)
}
