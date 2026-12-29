import { fileURLToPath } from 'node:url'
import { afterAll, beforeAll, describe, expect, it, vi } from 'vitest'
import { loadProjectAuth } from '@protobase/cli/auth'
import { configExports, createAdmin } from '@protobase/server'
import { buildAuthenticator, plainStoreDb } from '@protobase/server/internal'
import settings from '../protobase.config'
import * as config from './index'

// Build the API with the app's sign-in and MCP scope checks, without serving requests.

const root = fileURLToPath(new URL('..', import.meta.url))

describe('the app', () => {
  beforeAll(() => {
    vi.stubEnv('PROTOBASE_URL', 'http://localhost:5173')
    vi.stubEnv('PROTOBASE_SECRET', 'a-secret-only-this-test-uses-0123456789')
    vi.stubEnv('DATABASE_URL', 'postgres://nobody@127.0.0.1:1/none')
  })

  afterAll(() => {
    vi.unstubAllEnvs()
  })

  it('passes the startup checks with its own sign-in', async () => {
    const auth = await loadProjectAuth(root)
    const { resources, views, pages, userMenu, bottomBars, subscriptions } = configExports(config)
    const build = () =>
      createAdmin({
        resources,
        views,
        pages,
        ...(userMenu && { userMenu }),
        bottomBars,
        subscriptions,
        db: plainStoreDb(auth),
        authenticate: buildAuthenticator(settings.authenticate, auth),
        options: { mcp: settings.mcpEndpoint },
        auth,
      })
    expect(build).not.toThrow()
  }, 60_000)
})
