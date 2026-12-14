import { defineConfig } from 'vite'
import vue from '@vitejs/plugin-vue'

export default defineConfig({
  plugins: [vue()],
  server: {
    host: '127.0.0.1',
    port: 1420,
    strictPort: true,
    watch: { ignored: ['**/src-tauri/**'] },
    fs: { allow: ['.', '../../packages/orbit-motion/assets/codex-status'] },
  },
  build: {
    target: ['es2022', 'safari16'],
    rollupOptions: {
      output: {
        manualChunks: {
          terminal: ['@xterm/xterm', '@xterm/addon-fit'],
          qr: ['jsqr', 'qrcode'],
        },
      },
    },
  },
  clearScreen: false,
})
