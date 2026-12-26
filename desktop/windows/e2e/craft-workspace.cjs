const { _electron: electron } = require('playwright')
const fs = require('node:fs')
const path = require('node:path')
const os = require('node:os')
const assert = require('node:assert/strict')
const root = path.resolve(__dirname, '..')
const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'craft-check-'))
const out = process.env.CRAFT_TEST_OUTPUT || dir
const env = {
  ...process.env,
  WAYLAND_DISPLAY: '',
  XDG_SESSION_TYPE: 'x11',
  HOME: dir,
  USERPROFILE: dir,
  APPDATA: path.join(dir, 'Roaming'),
  LOCALAPPDATA: path.join(dir, 'Local'),
  ProgramData: path.join(dir, 'Programs'),
  XDG_CONFIG_HOME: path.join(dir, '.config'),
  XDG_DATA_HOME: path.join(dir, '.local/share'),
  XDG_CACHE_HOME: path.join(dir, '.cache'),
  OMI_E2E: '1',
  OMI_E2E_FAKE_AUTH: '1',
  OMI_E2E_SETUP: '1',
  OMI_AUTOMATION: '0',
  OMI_SKIP_TUNNEL: '1',
  OMI_OZONE: 'x11'
}
const folder = path.join(dir, 'Documents', 'Samples')
fs.mkdirSync(folder, { recursive: true })
fs.writeFileSync(path.join(folder, 'copper-probe.txt'), 'hiddenBodyProbe')
fs.writeFileSync(path.join(folder, 'timeline-demo.md'), 'second example')
const wav = path.resolve(
  root,
  '../../backend/testing/release_fixtures/transcription-release-probe.wav'
)
const args = [
  path.join(root, 'out/main/index.js'),
  '--user-data-dir=' + path.join(dir, 'profile'),
  '--disable-gpu',
  '--use-fake-ui-for-media-stream',
  '--use-fake-device-for-media-stream',
  '--use-file-for-fake-audio-capture=' + wav
]
if (process.platform === 'linux') args.push('--ozone-platform=x11')
let pcmBytes = 0
// Use a separate loopback port so a real Brain is never part of this fixture.
const fixture = require('node:http').createServer(async (req, res) => {
  res.setHeader('Access-Control-Allow-Origin', '*')
  res.setHeader('Access-Control-Allow-Headers', 'authorization, content-type, *')
  res.setHeader('Access-Control-Allow-Methods', 'GET, POST, PUT, PATCH, DELETE, OPTIONS')
  const url = new URL(req.url, 'http://127.0.0.1:18976')
  const send = (json) => {
    res.setHeader('Content-Type', 'application/json')
    res.end(JSON.stringify(json))
  }
  if (req.method === 'OPTIONS') {
    res.writeHead(204)
    return res.end()
  }
  if (url.pathname === '/v1/thoth/state')
    return send({
      seq: 1,
      presence: 'available',
      turns: [],
      working_context: { revision: 1, recent_findings: [] },
      runs: [],
      persona: { name: 'Thoth', style: '', voice: '', interests: [], preferences: [], autonomy: [] }
    })
  if (url.pathname === '/v1/thoth/events') {
    res.writeHead(200, { 'Content-Type': 'text/event-stream' })
    return res.write(': ready\n\n')
  }
  if (url.pathname === '/v1/chat/transcribe') {
    const chunks = []
    for await (const chunk of req) chunks.push(chunk)
    const data = Buffer.concat(chunks)
    if (data.includes(Buffer.from('RIFF')) && data.includes(Buffer.from('WAVE')))
      pcmBytes = data.length
    return send({ text: 'Fixture dictation ready' })
  }
  if (url.pathname === '/v1/devices')
    return send({ devices: [{ id: 'fixture-room', name: 'Room1', online: true }] })
  if (url.pathname.includes('tasks')) return send([])
  res.statusCode = 404
  send({ detail: 'No fixture' })
})
async function run() {
  assert.equal(process.env.CRAFT_FIXTURE_BUILD, '1', 'Use the isolated fixture build')
  await new Promise((resolve, reject) =>
    fixture.once('error', reject).listen(18976, '127.0.0.1', resolve)
  )
  const app = await electron.launch({ args, env, timeout: 20000 })
  let page
  try {
    app.process().stderr.on('data', (d) => {
      if (/error|Exception|failed/i.test(String(d))) console.log(String(d).slice(0, 250))
    })
    await app.firstWindow()
    for (let i = 0; i < 100; i++) {
      page = app
        .windows()
        .find(
          (w) =>
            w.url().includes('index.html') &&
            !/bar|toast|capture|tray|overlay/.test(w.url().split('#')[1] || '')
        )
      if (page) break
      await new Promise((r) => setTimeout(r, 100))
    }
    assert(page, 'missing main window')
    page.setDefaultTimeout(9000)
    page.on('console', (m) => {
      if (m.type() === 'error' && /CORS|Content Security Policy|thoth\/state/.test(m.text()))
        console.log('network', m.text().slice(0, 220))
    })
    page.on('response', (r) => {
      if (r.url().includes('thoth/state')) console.log('state response', r.status())
    })
    page.on('requestfailed', (req) => {
      if (req.url().includes('/v1/thoth/'))
        console.log('request failed', req.url().split('?')[0], req.failure())
    })

    const errors = []
    page.on('pageerror', (e) => errors.push(e.message))

    page.on('pageerror', (e) => console.log('renderer error', e.message))
    const click = async (name) => page.getByRole('button', { name, exact: true }).first().click()
    const snap = async (name) => {
      await page.waitForTimeout(350)
      await page.screenshot({ path: path.join(out, name + '.png') })
    }

    await page.getByText('Start at login', { exact: true }).waitFor()
    await snap('capture-setup')
    assert.equal(await page.locator('input:checked').count(), 0)
    await click('Continue')
    await click('Index this computer')
    await page.getByText(/entries indexed/).waitFor({ timeout: 30000 })
    console.log('index', await page.evaluate(() => window.omi.indexFilesStatus()))
    const search = async (q) => page.evaluate((q) => window.omi.kgSearchFiles(q), q)
    assert.equal((await search('copper')).length, 1)
    assert.equal((await search('hiddenBodyProbe')).length, 0)
    await click('Continue')
    await click('Open Thothcraft')
    await page.getByRole('navigation', { name: 'Thothcraft workspace' }).waitFor()
    assert.equal((await page.evaluate(() => window.omi.rewindGetSettings())).captureEnabled, false)
    console.log('onboarding passed')
    await snap('timeline')
    await click('Tasks')
    await snap('tasks')
    await click('File index')
    const field = page.getByPlaceholder('Find a file or folder')
    await field.fill('copper')
    await page.getByText('copper-probe.txt', { exact: true }).waitFor()
    assert.equal(await page.getByText('timeline-demo.md', { exact: true }).count(), 0)
    await snap('files')
    await click('Devices')
    await snap('devices')
    await click('Settings')
    await snap('settings')
    await page.getByRole('navigation', { name: 'Settings' }).waitFor()
    const rail = page.getByRole('navigation', { name: 'Settings' })
    for (const b of await rail.locator('section button').all()) {
      await b.click()
      await page.waitForTimeout(240)
      console.log('setting', await b.innerText(), await b.getAttribute('aria-current'))
    }
    for (const tool of [
      'Chat with Thoth',
      'Conversations',
      'Screen history',
      'Memories',
      'Notes',
      'To-do list',
      'Goals'
    ]) {
      await click('More tools')
      await click(tool)
      await page.waitForTimeout(240)
      assert.equal(
        page.url().split('#').pop(),
        ['/assistant', '/conversations', '/rewind', '/memories', '/notes', '/tasks', '/goals'][
          [
            'Chat with Thoth',
            'Conversations',
            'Screen history',
            'Memories',
            'Notes',
            'To-do list',
            'Goals'
          ].indexOf(tool)
        ]
      )
      await snap(tool.replaceAll(' ', '-'))
      console.log('tool', tool, page.url().split('#').pop())
    }
    await click('Timeline')
    if (process.env.CRAFT_TEST_XVFB === '1' && process.platform === 'linux') {
      assert.match(process.env.DISPLAY, /^:[1-9][0-9]+$/)
      await click('Settings')
      await rail.getByRole('button', { name: 'Capture and chat', exact: true }).click()
      const screenToggle = page.locator('[aria-label="Screen Capture"]:visible').first()
      const count = () => page.evaluate(() => window.omi.rewindFrameCount())
      const before = await count()
      await screenToggle.click()
      try {
        assert.equal(
          (await page.evaluate(() => window.omi.rewindGetSettings())).captureEnabled,
          true
        )
        await click('Timeline')
        for (let i = 0; i < 18 && (await count()) === before; i++) await page.waitForTimeout(240)
        console.log('screen frames', before, await count())
      } finally {
        await page.evaluate(async () =>
          window.omi.rewindSetSettings({
            ...(await window.omi.rewindGetSettings()),
            captureEnabled: false
          })
        )
      }
      if ((await count()) === before) errors.push('No screen frame')
    }
    const registered = await app.evaluate(({ globalShortcut }) =>
      globalShortcut.isRegistered('CommandOrControl+Shift+Space')
    )
    console.log('panel hotkey registered', registered)
    if (process.env.CRAFT_TEST_XVFB === '1' && process.platform === 'linux') {
      require('node:child_process').execFileSync('python3', [
        '-c',
        `
from ctypes import *
x=CDLL("libX11.so.6");t=CDLL("libXtst.so.6")
x.XOpenDisplay.restype=c_void_p
d=c_void_p(x.XOpenDisplay(None));assert d
for key,press in [(37,1),(50,1),(65,1),(65,0),(50,0),(37,0)]:t.XTestFakeKeyEvent(d,key,press,0)
x.XSync(d,0)
`
      ])
    } else await click('Ask Thoth')
    await page.waitForTimeout(1300)
    const tray = app.windows().find((w) => w.url().includes('thoth-tray'))
    assert(tray, 'quick panel did not open')
    console.log('tray state', (await tray.locator('body').innerText()).slice(0, 80))
    await tray.getByText('Edge Brain connected').waitFor({ timeout: 5000 })
    const mod = process.platform === 'darwin' ? 'Meta' : 'Control'
    await tray.keyboard.down(mod)
    await tray.keyboard.down('Shift')
    await tray.keyboard.down('m')
    await tray.waitForTimeout(3000)
    await tray.keyboard.up('m')
    await tray.keyboard.up('Shift')
    await tray.keyboard.up(mod)
    await tray.waitForTimeout(2200)
    console.log(
      'dictation',
      pcmBytes,
      await tray.locator('textarea').inputValue(),
      (await tray.locator('body').innerText()).slice(-160)
    )
    assert(pcmBytes > 10000)
    assert.equal(await tray.locator('textarea').inputValue(), 'Fixture dictation ready')
    assert.equal(errors.length, 0, errors.join())
    console.log('diagnostics', await page.evaluate(() => window.omi.rewindCaptureDiagnostics()))
    console.log(
      'windows',
      app.windows().map((w) => w.url().split('#').pop())
    )
  } catch (e) {
    console.error('failure', e)
    if (page) {
      console.log(
        'page',
        page.url(),
        (
          await page
            .locator('body')
            .innerText({ timeout: 1000 })
            .catch(() => '')
        ).slice(0, 450)
      )
      await page.screenshot({ path: path.join(out, 'failure.png'), timeout: 2000 }).catch(() => {})
    }
    throw e
  } finally {
    await app.close()
  }
}
run()
  .finally(() => {
    fixture.closeAllConnections()
    fixture.close()
  })
  .catch((e) => {
    console.error(e)
    process.exitCode = 1
  })
