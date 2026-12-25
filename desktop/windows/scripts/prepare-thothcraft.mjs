// Build locally. An explicit HTTPS origin prevents packaging a developer's
// LAN IP or silently targeting a nonexistent Brain on the customer's PC.
import { parseEnv } from 'node:util'
import { createHash } from 'node:crypto'
import { existsSync, readFileSync, writeFileSync, createReadStream } from 'node:fs'
import { spawnSync } from 'node:child_process'
import { fileURLToPath, pathToFileURL } from 'node:url'
import { resolve } from 'node:path'

const root = fileURLToPath(new URL('../', import.meta.url))
const profile = parseEnv(readFileSync(resolve(root, 'config/thothcraft-edge.conf'), 'utf8'))

export function buildEnv(input) {
  if (!input) throw new Error('Specify the paired Brain HTTPS origin.')
  const url = new URL(input)
  if (url.protocol !== 'https:' || url.username || url.password || url.pathname !== '/' ||
      url.search || url.hash || url.href !== url.origin + '/' ||
      /^(localhost|.*\.localhost|127\..*|0\.0\.0\.0|\[::1\])$/i.test(url.hostname)) {
    throw new Error('Use the Brain HTTPS origin without credentials, path or query.')
  }
  if (profile.VITE_FIREBASE_PROJECT_ID !== 'thothcraft' || !profile.VITE_FIREBASE_API_KEY ||
      profile.VITE_FIREBASE_AUTH_DOMAIN !== 'thothcraft.firebaseapp.com' ||
      profile.VITE_OMI_AUTH_API_BASE !== 'https://api.thothcraft.com') {
    throw new Error('Invalid Thothcraft project configuration.')
  }
  return { ...profile, VITE_THOTHCRAFT_EDGE: '1', VITE_OMI_API_BASE: url.origin,
    VITE_OMI_DESKTOP_API_BASE: url.origin, VITE_OMI_API_KEY: '', VITE_POSTHOG_KEY: '' }
}

function run(args, env) {
  const result = spawnSync('pnpm', args, { cwd: root, stdio: 'inherit', env,
    shell: process.platform === 'win32' })
  if (result.error) throw result.error
  if (result.status !== 0) throw new Error('Desktop build stage failed: ' + args[0])
}

async function main() {
  const config = buildEnv(process.argv[2])
  const env = { ...process.env, ...config }
  if (process.argv[3] === '--check') {
    console.log('Edge profile validated. Packaging and publication skipped.')
    return
  }
  if (process.platform !== 'win32' || process.arch !== 'x64') {
    throw new Error('Build on Windows x64 with Node 22, pnpm 10 and .NET 8.')
  }
  const version = JSON.parse(readFileSync(resolve(root, 'package.json'), 'utf8')).version
  if (!/^\d+\.\d+\.\d+$/.test(version)) throw new Error('Invalid package version')
  for (const name of ['ocr', 'audio', 'automation']) {
    run(['run', 'build:' + name + '-helper'], env)
    const file = 'win-' + name + '-helper'
    if (!existsSync(resolve(root, 'resources', file, file + '.exe'))) throw new Error('Missing ' + file)
  }
  run(['exec', 'vitest', 'run', 'remoteAccess', 'thoth', 'src/renderer/src/routes/manifest.test.ts'], env)
  run(['run', 'build:win'], env)
  const resource = resolve(root, 'dist/win-unpacked/resources/scripts/Enable-ThothcraftSSH.ps1')
  if (!readFileSync(resource).equals(readFileSync(resolve(root, 'scripts/Enable-ThothcraftSSH.ps1')))) {
    throw new Error('Packaged SSH setup helper does not match the tested source.')
  }
  const name = 'thothcraft-windows-setup-' + version + '.exe'
  const sha = createHash('sha256')
  for await (const chunk of createReadStream(resolve(root, 'dist', name))) sha.update(chunk)
  writeFileSync(resolve(root, 'dist', name + '.sha256'), sha.digest('hex') + '  ' + name + '\n')
  console.log('Local test installer prepared. No release has been published.')
}

if (process.argv[1] && pathToFileURL(resolve(process.argv[1])).href === import.meta.url) await main()
