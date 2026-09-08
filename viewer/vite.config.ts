import { defineConfig } from 'vitest/config'
import react from '@vitejs/plugin-react'

// The production build lands in chassis_devtools/ui, which
// `dart run chassis_devtools:viewer` serves (and pub publish ships).
export default defineConfig({
  plugins: [react()],
  build: {
    outDir: '../chassis_devtools/ui',
    emptyOutDir: true,
    sourcemap: false,
  },
  server: {
    port: 5173,
    // During development the API/WebSocket server runs on 9137:
    //   dart run chassis_devtools:viewer --no-open
    proxy: {
      '/api': 'http://127.0.0.1:9137',
      '/ws': { target: 'ws://127.0.0.1:9137', ws: true },
    },
  },
  test: {
    environment: 'node',
    include: ['src/**/*.test.ts'],
  },
})
