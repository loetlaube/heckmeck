import { fileURLToPath } from 'node:url'
import { defineConfig } from 'vite'

const local = (path) => fileURLToPath(new URL(path, import.meta.url))

export default defineConfig({
  base: './',
  server: {
    fs: {
      allow: [local('./'), local('../tests/fixtures/')],
    },
  },
})
