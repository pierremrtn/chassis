// Validates a trace document against chassis_telemetry/trace.schema.json.
//   node scripts/validate-trace.mjs path/to/trace.chassis-trace.json
import Ajv2020 from 'ajv/dist/2020.js'
import addFormats from 'ajv-formats'
import { readFileSync } from 'node:fs'
import { dirname, resolve } from 'node:path'
import { fileURLToPath } from 'node:url'

const here = dirname(fileURLToPath(import.meta.url))
const schema = JSON.parse(readFileSync(resolve(here, '../../chassis_telemetry/trace.schema.json'), 'utf8'))
const file = process.argv[2]
if (!file) {
  console.error('usage: validate-trace.mjs <trace.json>')
  process.exit(64)
}
const text = readFileSync(file, 'utf8')
let doc
try {
  doc = JSON.parse(text)
} catch {
  // NDJSON: header line + events
  const lines = text.split('\n').filter((l) => l.trim())
  const header = JSON.parse(lines[0])
  doc = { ...header, events: lines.slice(1).map((l) => JSON.parse(l)) }
}
const ajv = new Ajv2020({ allErrors: true, strict: false })
addFormats(ajv)
const validate = ajv.compile(schema)
if (validate(doc)) {
  console.log(`${file}: valid (${doc.events.length} events)`)
} else {
  console.error(`${file}: INVALID`)
  for (const err of validate.errors.slice(0, 30)) {
    console.error(`  ${err.instancePath || '/'} ${err.message}`)
  }
  process.exit(1)
}
