import { execFileSync } from 'node:child_process'
import { createHash, randomUUID } from 'node:crypto'
import { Kysely, PostgresDialect } from 'kysely'
import { Client, Pool } from 'pg'
import { expect, it, onTestFinished, vi } from 'vitest'
import { f, resource } from '@protobase/schema'
import { authSchemaMigration, createAdmin, createUser, defineTool, jobsSchemaSql } from '@protobase/server'
import { buildAppAuth, buildAuthenticator } from '@protobase/server/internal'
import config from '../protobase.config'

const issuer = 'https://identity.example.com'
const audience = 'https://app.example.com'
const person = { email: 'person@example.com', password: randomUUID(), role: 'admin' }
type App = ReturnType<typeof createAdmin>

// Only create temporary databases on the local Postgres used by development and CI.
const host = process.env.DATABASE_URL && new URL(process.env.DATABASE_URL).hostname
const localPostgres = host === 'localhost' || host === '127.0.0.1' || host === '[::1]'

async function database() {
  const url = new URL(process.env.DATABASE_URL!)
  const server = new Client({ connectionString: url.href })
  await server.connect()
  const name = 'device_' + randomUUID().replaceAll('-', '')
  url.pathname = '/' + name
  const pool = new Pool({ connectionString: url.href })
  const db = new Kysely({ dialect: new PostgresDialect({ pool }) })
  onTestFinished(() => server.end())
  await server.query('create database ' + name)
  onTestFinished(async () => {
    await db.destroy()
    await server.query('drop database ' + name)
  })
  execFileSync('bun', ['run', 'db:migrate'], { env: { ...process.env, DATABASE_URL: url.href } })
  return { db, pool }
}

async function connect(app: App) {
  const redirect_uri = 'http://127.0.0.1:33418/callback'
  const post = (path: string, body: object, cookie = '') => app.request(issuer + '/api/auth/' + path, {
    method: 'POST', headers: { 'content-type': 'application/json', ...(cookie && { cookie, origin: issuer }) },
    body: JSON.stringify(body),
  })
  const login = await post('sign-in/email', { email: person.email, password: person.password })
  expect(login.status).toBe(200)
  const cookie = login.headers.getSetCookie().map(value => value.split(';')[0]).join('; ')

  const registration = await post('oauth2/register', { redirect_uris: [redirect_uri], token_endpoint_auth_method: 'none', client_name: 'Test' })
  expect(registration.status).toBe(201)
  const { client_id } = await registration.json()
  const code_verifier = randomUUID() + randomUUID()
  const query = new URLSearchParams({
    client_id, redirect_uri, response_type: 'code', resource: issuer + '/api/mcp', state: randomUUID(),
    code_challenge_method: 'S256', code_challenge: createHash('sha256').update(code_verifier).digest('base64url'),
  })
  const redirect = await app.request(issuer + '/api/auth/oauth2/authorize?' + query, {
    headers: { cookie, 'sec-fetch-mode': 'navigate', accept: 'text/html' },
  })
  expect(redirect.status).toBe(302)
  const oauthQuery = (url: string) => new URL(url, issuer).search.slice(1)
  const resume = await post('oauth2/continue', { postLogin: true, oauth_query: oauthQuery(redirect.headers.get('location')!) }, cookie)
  expect(resume.status).toBe(200)
  const allow = await post('oauth2/consent', { accept: true, oauth_query: oauthQuery((await resume.json()).url) }, cookie)
  expect(allow.status).toBe(200)

  const code = new URL((await allow.json()).url).searchParams.get('code')!
  const response = await app.request(issuer + '/api/auth/oauth2/token', {
    method: 'POST', body: new URLSearchParams({ client_id, redirect_uri, code, code_verifier, grant_type: 'authorization_code' }),
  })
  expect(response.status).toBe(200)
  return (await response.json()).access_token
}

async function call(app: App, origin: string, token: string, name: string, args: object, answer = {}) {
  const version = '2026-07-28'
  const response = await app.request(origin + '/api/mcp', {
    method: 'POST',
    headers: {
      authorization: 'Bearer ' + token, host: new URL(origin).host, 'content-type': 'application/json',
      accept: 'application/json, text/event-stream', 'mcp-protocol-version': version, 'mcp-method': 'tools/call', 'mcp-name': name,
    },
    body: JSON.stringify({ jsonrpc: '2.0', id: 1, method: 'tools/call', params: {
      name, arguments: args, ...answer, _meta: {
        'io.modelcontextprotocol/protocolVersion': version,
        'io.modelcontextprotocol/clientCapabilities': { elicitation: { form: {} } },
        'io.modelcontextprotocol/clientInfo': { name: 'Test', version: '1' },
      },
    } }),
  })
  const text = await response.text()
  expect(response.status, text).toBe(200)
  const { result, error } = JSON.parse(text.match(/^data: (.*)$/m)?.[1] ?? text)
  expect(error).toBeUndefined()
  return result
}

it.runIf(localPostgres && config.auth && config.auth.mcp)('a signed-in device reads records and creates one only after approval', async () => {
  const local = await database()
  await local.pool.query("create table notes (id serial primary key, title text not null); insert into notes (title) values ('First')")
  const notes = resource('notes').table('notes').fields({ id: f.integer().readOnly().dbDefault(), title: f.text() }).primaryKey(r => r.id)

  // A second app acts as the identity provider. Its tool uses the person's MCP connection.
  const parent = await database()
  const provider = await buildAppAuth({
    baseURL: issuer, secret: randomUUID(), mcp: true, openIdProvider: { subject: 'grant', audiences: [audience] },
  }, parent)
  const migration = await authSchemaMigration(provider)
  if (migration) await parent.pool.query(migration)
  await parent.pool.query(jobsSchemaSql())
  await createUser(provider, person)
  let token = ''
  const signIn = defineTool({
    name: 'connect_device', description: 'Sign in a device', parameters: { type: 'object', properties: {} },
    run: async (_, { openIdProvider }) => {
      const result = await openIdProvider!.signInDevice({ audience, provider: 'oidc', deviceName: 'Test' })
      if (result.status === 'signed-in') token = await openIdProvider!.issueDeviceToken({ audience }, 'access')
      return result.status
    },
  })
  const identity = createAdmin({
    db: parent.db, auth: provider, resources: [], authenticate: buildAuthenticator({}, provider), options: { mcp: { tools: [signIn] } },
  })

  onTestFinished(() => {
    vi.unstubAllEnvs()
    vi.unstubAllGlobals()
  })
  vi.stubEnv('PROTOBASE_SIGN_IN_ISSUER', issuer)
  vi.stubEnv('PROTOBASE_SIGN_IN_TOKENS', 'true')
  vi.stubEnv('PROTOBASE_SIGN_IN_DEVICES', 'true')
  vi.stubEnv('PROTOBASE_SIGN_IN_MCP', 'true')
  // Route discovery, key lookup and device sign-in to the two real handlers in process.
  vi.stubGlobal('fetch', (input: RequestInfo | URL, init?: RequestInit) => {
    const request = new Request(input, init)
    return (new URL(request.url).origin === issuer ? identity : app).request(request)
  })
  const auth = await buildAppAuth({ ...config.auth, baseURL: audience, secret: randomUUID() }, local)
  await createUser(auth, person)
  const app = createAdmin({
    db: local.db, auth, resources: [notes], authenticate: buildAuthenticator(config.authenticate, auth), options: { mcp: config.mcpEndpoint },
  })

  const signedIn = await call(identity, issuer, await connect(identity), 'connect_device', {})
  expect(signedIn.content[0].text).toBe('signed-in')
  const read = await call(app, audience, token, 'list_records', { resource: 'notes' })
  expect(read.content[0].text).toContain('First')

  const create = (answer = {}) => call(app, audience, token, 'create_record', { resource: 'notes', data: { title: 'Second' } }, answer)
  const titles = async () => (await local.pool.query('select title from notes order by id')).rows
  const asked = await create()
  expect(asked.resultType).toBe('input_required')
  const key = Object.keys(asked.inputRequests)[0]!
  expect(asked.inputRequests[key]).toMatchObject({ method: 'elicitation/create', params: { message: expect.stringContaining('Second') } })
  expect(await titles()).toEqual([{ title: 'First' }])
  const approved = await create({ requestState: asked.requestState, inputResponses: { [key]: { action: 'accept', content: { approve: true } } } })
  expect(approved.resultType).toBe('complete')
  expect(await titles()).toEqual([{ title: 'First' }, { title: 'Second' }])
  expect((await create()).resultType).toBe('input_required')
}, 30000)
