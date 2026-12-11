import react from '@vitejs/plugin-react'
import tailwindcss from '@tailwindcss/vite'
import { defineConfig, loadEnv } from 'vite'

// Dev only: run the Vercel functions for /api/auth/* and /api/sb/* inside the
// Vite dev server, so cookie mode (VITE_AUTH_MODE=cookie) works with
// `npm run dev`. In production Vercel runs api/*.js itself.
function devApi(env) {
  return {
    name: 'ul-dev-api',
    apply: 'serve',
    configureServer(server) {
      server.middlewares.use(async (req, res, next) => {
        const url = req.url || ''
        const route = url.startsWith('/api/auth/') ? '/api/auth.js' : url.startsWith('/api/sb/') ? '/api/sb.js' : null
        if (!route) return next()
        try {
          const mod = await server.ssrLoadModule(route)
          const handler = route === '/api/auth.js' ? mod.handleAuth : mod.handleProxy
          const chunks = []
          for await (const chunk of req) chunks.push(chunk)
          const body = chunks.length && !['GET', 'HEAD'].includes(req.method) ? Buffer.concat(chunks) : undefined
          const headers = new Headers()
          for (const [k, v] of Object.entries(req.headers)) if (v != null) headers.set(k, Array.isArray(v) ? v.join(', ') : String(v))
          const request = new Request(`http://${req.headers.host}${url}`, { method: req.method, headers, body })
          const response = await handler(request, { env })
          res.statusCode = response.status
          response.headers.forEach((value, key) => { if (key !== 'set-cookie') res.setHeader(key, value) })
          const cookies = response.headers.getSetCookie?.() || []
          if (cookies.length) res.setHeader('Set-Cookie', cookies)
          res.end(Buffer.from(await response.arrayBuffer()))
        } catch (error) {
          server.config.logger.error(`[ul-dev-api] ${error.message}`)
          res.statusCode = 500
          res.end(JSON.stringify({ error: { message: 'Dev API error' } }))
        }
      })
    },
  }
}

// Dev only, with VITE_LIVE_CLASS_LOCAL_DEMO=true: keeps the live class sample
// data (src/services/liveClassLocalDemo.js) in this dev server, so a student and
// a teacher signed in in two windows share the same classes. In memory only.
function liveClassDemo(env) {
  return {
    name: 'ul-live-class-demo',
    apply: 'serve',
    configureServer(server) {
      if (env.VITE_LIVE_CLASS_LOCAL_DEMO !== 'true') return
      let db = null
      server.middlewares.use('/__live-class-demo', async (req, res) => {
        const send = (status, data) => { res.statusCode = status; res.setHeader('Content-Type', 'application/json'); res.end(JSON.stringify(data)) }
        if (req.method !== 'POST') return send(405, { error: 'Use POST' })
        try {
          const chunks = []
          let size = 0
          for await (const chunk of req) { size += chunk.length; if (size > 20000) return send(413, { error: 'Too large' }); chunks.push(chunk) }
          const { action, body } = JSON.parse(Buffer.concat(chunks).toString() || '{}')
          const demo = await server.ssrLoadModule('/src/services/liveClassLocalDemo.js')
          if (!db || action === 'reset') db = demo.seed()
          if (action === 'reset') return send(200, { ok: true })
          send(200, demo.run(db, String(action || ''), body || {}))
        } catch (error) {
          send(error.status || 400, { error: error.message || 'Demo error', ...(error.code ? { code: error.code } : {}) })
        }
      })
    },
  }
}

// https://vite.dev/config/
export default defineConfig(({ mode }) => {
  const env = loadEnv(mode, process.cwd(), '')
  return {
    plugins: [react(), tailwindcss(), devApi(env), liveClassDemo(env)],
  }
})
