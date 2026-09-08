// Copies the chassis_telemetry fixture trace into public/ so the viewer can
// open it from the home screen ("Open sample trace") in development.
import { copyFileSync, mkdirSync } from 'node:fs'
import { dirname, resolve } from 'node:path'
import { fileURLToPath } from 'node:url'

const here = dirname(fileURLToPath(import.meta.url))
const src = resolve(here, '../../chassis_telemetry/test/fixtures/sample.chassis-trace.json')
const dst = resolve(here, '../public/sample.chassis-trace.json')
mkdirSync(dirname(dst), { recursive: true })
copyFileSync(src, dst)
console.log(`copied ${src} → ${dst}`)
