import { test } from 'vitest'
import assert from 'node:assert/strict'
import { buildEnv } from './prepare-thothcraft.mjs'

test('edge builds bind desktop requests and the Google broker independently', () => {
  const env = buildEnv('https://brain.example.test:8443/')
  assert.equal(env.VITE_OMI_API_BASE, 'https://brain.example.test:8443')
  assert.equal(env.VITE_OMI_DESKTOP_API_BASE, env.VITE_OMI_API_BASE)
  assert.equal(env.VITE_OMI_AUTH_API_BASE, 'https://api.thothcraft.com')
  assert.equal(env.VITE_FIREBASE_PROJECT_ID, 'thothcraft')
  assert.equal(env.VITE_THOTHCRAFT_EDGE, '1')
})
test('do not ship a development origin or credentials in an installer', () => {
  for (const url of ['', 'http://brain.test', 'https://127.0.0.1', 'https://localhost',
    'https://brain.test/auth', 'https://brain.test/?token=example', 'https://u:p@brain.test']) {
    assert.throws(() => buildEnv(url))
  }
})

test('the packaged SSH helper retains the scripts directory', async () => {
  const { readFileSync } = await import('node:fs')
  const read = path => readFileSync(new URL(path, import.meta.url), 'utf8')
  assert.match(read('../electron-builder.config.mjs'), /'scripts\/Enable-ThothcraftSSH\.ps1'/)
  assert.match(read('../src/main/ipc/remoteAccess.ts'), /join\(process\.resourcesPath, 'scripts', 'Enable-ThothcraftSSH\.ps1'\)/)
  assert.match(read('./prepare-thothcraft.mjs'), /win-unpacked\/resources\/scripts\/Enable-ThothcraftSSH\.ps1/)
})
