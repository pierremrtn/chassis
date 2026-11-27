import { defineConfig } from 'vitest/config'
import react from '@vitejs/plugin-react'
import { readFileSync } from 'node:fs'
import { resolve } from 'node:path'
import { fileURLToPath } from 'node:url'

// The production build lands in chassis_devtools/ui, which
// `dart run chassis_devtools:viewer` serves. Release preparation embeds it.
export default defineConfig(({ mode, command }) => ({
  base: mode === 'demo' ? './' : '/',
  // Demo builds bundle their own trace without replacing the sample used by
  // a running source-development server in public/.
  publicDir: mode === 'demo' && command === 'build' ? false : 'public',
  plugins: [react(), {
    name: 'chassis-demo-trace',
    apply: 'build',
    generateBundle() {
      if (mode !== 'demo') return
      const path = process.env.CHASSIS_SAMPLE_TRACE
        ? resolve(process.env.CHASSIS_SAMPLE_TRACE)
        : fileURLToPath(new URL('../chassis_trace/test/fixtures/sample.chassis-trace.json', import.meta.url))
      this.emitFile({ type: 'asset', fileName: 'sample.chassis-trace.json', source: readFileSync(path) })
      this.emitFile({ type: 'asset', fileName: 'favicon.svg', source: readFileSync(new URL('./public/favicon.svg', import.meta.url)) })
    },
  }],
  build: {
    outDir: mode === 'demo' ? 'dist/demo' : '../chassis_devtools/ui',
    emptyOutDir: true,
    sourcemap: false,
  },
  server: {
    port: 5173,
    // During development the API/WebSocket server runs on 9137:
    //   dart run chassis_devtools:viewer --no-open
    proxy: mode === 'demo' ? undefined : {
      '/api': `http://127.0.0.1:${process.env.VITE_CHASSIS_DEVTOOLS_PORT ?? '9137'}`,
      '/ws': { target: `ws://127.0.0.1:${process.env.VITE_CHASSIS_DEVTOOLS_PORT ?? '9137'}`, ws: true },
    },
  },
  test: {
    environment: 'node',
    include: ['src/**/*.test.ts'],
  },
}))
