// Electron wiring for edge-brain SSH remote access. The provisioning logic is
// Electron-free (src/main/remoteAccess.ts); this file supplies the one-time
// consent dialog, consent persistence, and the elevated sshd-enable shell-out.
import { app, dialog, ipcMain, shell } from 'electron'
import { obsidianNote } from '../thothObsidian'
import { execFile } from 'node:child_process'
import { promisify } from 'node:util'
import { appendFileSync, readFileSync, writeFileSync } from 'fs'
import { join } from 'path'
import { hostname, networkInterfaces, userInfo } from 'os'
import { privateIPv4, provisionRemoteAccess } from '../remoteAccess'

const execFileAsync = promisify(execFile)

function remoteAccessLog(msg: string, extra?: unknown): void {
  const line = `[${new Date().toISOString()}] ${msg}${extra !== undefined ? ' ' + JSON.stringify(extra) : ''}`
  console.log('[remote-access]', line)
  try {
    appendFileSync(join(app.getPath('userData'), 'remote-access.log'), line + '\n')
  } catch {
    /* best-effort logging only */
  }
}

function consentFile(): string {
  return join(app.getPath('userData'), 'remote-access-consent.json')
}

function readConsent(): boolean | null {
  try {
    const doc = JSON.parse(readFileSync(consentFile(), 'utf8')) as { granted?: boolean }
    return typeof doc.granted === 'boolean' ? doc.granted : null
  } catch {
    return null
  }
}

function saveConsent(granted: boolean): void {
  try {
    writeFileSync(consentFile(), JSON.stringify({ granted, at: new Date().toISOString() }))
  } catch {
    /* non-fatal: the prompt will simply re-ask next sign-in */
  }
}

/** The packaged script requests Windows elevation through the normal UAC dialog. */
async function enableSshd(sources: string[]): Promise<void> {
  if (process.platform === 'win32') {
    const account = userInfo().username.toLowerCase()
    if (!/^[a-z0-9_.][a-z0-9_.-]{0,63}$/.test(account) || !sources.length || !sources.every(privateIPv4)) {
      throw new Error('A Windows account and private Brain address are required.')
    }
    const helper = app.isPackaged
      ? join(process.resourcesPath, 'scripts', 'Enable-ThothcraftSSH.ps1')
      : join(app.getAppPath(), 'scripts', 'Enable-ThothcraftSSH.ps1')
    const shell = join(process.env.SystemRoot || 'C:\\Windows', 'System32', 'WindowsPowerShell', 'v1.0', 'powershell.exe')
    const run = [
      "$ErrorActionPreference = 'Stop'",
      '$params = \'-NoProfile -File "\' + $env:THOTH_HELPER + \'" -Account "\' + $env:THOTH_ACCOUNT + \'" -Sources "\' + $env:THOTH_SOURCES + \'"\'',
      '$proc = Start-Process -FilePath (Join-Path $PSHOME powershell.exe) -ArgumentList $params -Verb RunAs -Wait -PassThru',
      'exit $proc.ExitCode'
    ].join('; ')
    try {
      await execFileAsync(shell, ['-NoProfile', '-NonInteractive', '-Command', run], {
        timeout: 1200000,
        env: { ...process.env, THOTH_HELPER: helper, THOTH_ACCOUNT: account, THOTH_SOURCES: sources.join(',') }
      })
    } catch (error) {
      if ((error as { code?: number }).code === 3010) throw new Error('Restart Windows and reopen Thothcraft to finish setup.')
      throw new Error('Windows could not enable OpenSSH. Check the administrator prompt and Windows Update.')
    }
    return
  }
  if (process.platform === 'darwin') {
    try {
      await execFileAsync(
        'osascript',
        ['-e', 'do shell script "systemsetup -setremotelogin on" with administrator privileges'],
        { timeout: 120_000 }
      )
    } catch {
      // macOS Ventura+ can refuse systemsetup without Full Disk Access; the
      // launchd path is the documented equivalent.
      await execFileAsync(
        'osascript',
        [
          '-e',
          'do shell script "launchctl load -w /System/Library/LaunchDaemons/ssh.plist" with administrator privileges'
        ],
        { timeout: 120_000 }
      )
    }
    return
  }
  if (process.platform === 'linux') {
    // Install openssh-server when missing, then enable it — pkexec raises the
    // desktop's own auth dialog, so the user's password is the second gate.
    await execFileAsync(
      'pkexec',
      [
        'sh',
        '-c',
        'systemctl cat ssh.service sshd.service >/dev/null 2>&1 || ' +
          '{ command -v apt-get >/dev/null && apt-get install -y openssh-server; } || ' +
          '{ command -v dnf >/dev/null && dnf install -y openssh-server; } || ' +
          '{ command -v pacman >/dev/null && pacman -S --noconfirm openssh; }; ' +
          'systemctl enable --now ssh.service 2>/dev/null || systemctl enable --now sshd.service'
      ],
      { timeout: 300_000 }
    )
    return
  }
  throw new Error(`remote access sshd enable not supported on ${process.platform}`)
}

/** sshd host public keys — world-readable on both macOS and Linux; generated
 *  by the openssh-server postinst on first install, so they exist right after
 *  enableSshd. Sent to the brain for known_hosts pinning (no TOFU). */
async function hostPublicKeys(): Promise<string[]> {
  const out: string[] = []
  for (const name of ['ssh_host_ed25519_key.pub', 'ssh_host_rsa_key.pub', 'ssh_host_ecdsa_key.pub']) {
    try {
      const root = process.platform === 'win32' ? join(process.env.ProgramData || 'C:\\ProgramData', 'ssh') : '/etc/ssh'
      const line = readFileSync(join(root, name), 'utf8').trim()
      if (line.startsWith('ssh-') || line.startsWith('ecdsa-')) out.push(line)
    } catch {
      /* key type absent on this host */
    }
  }
  return out
}

function lanAddresses(): string[] {
  const out: string[] = []
  for (const list of Object.values(networkInterfaces())) {
    for (const iface of list ?? []) {
      if (!iface.internal && iface.family === 'IPv4') out.push(iface.address)
    }
  }
  return out
}

async function promptConsent(): Promise<boolean> {
  const { response } = await dialog.showMessageBox({
    type: 'question',
    buttons: ['Allow', 'Not Now'],
    defaultId: 1,
    cancelId: 1,
    title: 'Enable remote access',
    message: 'Allow your Thothcraft brain to reach this computer over SSH?',
    detail:
      'Thothcraft will install or enable OpenSSH, ask for administrator permission, and authorize your paired Brain’s public key ' +
      'so your brain can run tasks on this machine. You can revoke it anytime by removing the key ' +
      'and disabling remote login.'
  })
  return response === 0
}

export function registerRemoteAccessHandlers(): void {
  ipcMain.handle('thoth:open-note', async (event, value: unknown) => {
    if (import.meta.env.VITE_THOTHCRAFT_EDGE !== '1' || event.senderFrame !== event.sender.mainFrame) return false
    const note = obsidianNote(value)
    if (!note) return false
    try {
      await shell.openExternal(note)
      return true
    } catch {
      return false
    }
  })
  let pending: ReturnType<typeof provisionRemoteAccess> | undefined
  ipcMain.handle('remote-access:provision', async (event, token: unknown) => {
    if (import.meta.env.VITE_THOTHCRAFT_EDGE !== '1' || event.senderFrame !== event.sender.mainFrame) {
      return { ok: false, error: 'Remote access is available only in the paired desktop app.' }
    }
    if (pending) return pending
    if (typeof token !== 'string' || !token) {
      return { ok: false, error: 'missing token' }
    }
    const apiBase = (import.meta.env.VITE_OMI_API_BASE as string | undefined)?.replace(/\/+$/, '')
    if (!apiBase) {
      return { ok: false, error: 'no brain API base configured' }
    }
    remoteAccessLog('remote access provisioning requested')
    const pin = join(app.getPath('userData'), 'paired-brain-key.pub')
    let trustedKey: string | undefined
    try { trustedKey = readFileSync(pin, 'utf8').trim() } catch (error) {
      if ((error as NodeJS.ErrnoException).code !== 'ENOENT') return { ok: false, error: 'Cannot read paired Brain identity.' }
    }
    pending = provisionRemoteAccess({
      platform: process.platform, trustedKey,
      rememberKey: (key) => writeFileSync(pin, key, { mode: 0o600 }),
      apiBase,
      token,
      homeDir: app.getPath('home'),
      sshUser: userInfo().username,
      deviceName: hostname(),
      addresses: lanAddresses(),
      consent: readConsent(),
      promptConsent,
      saveConsent,
      enableSshd,
      hostPublicKeys,
      log: remoteAccessLog
    })
    const result = await pending.finally(() => { pending = undefined })
    if (!result.ok) {
      void dialog.showMessageBox({ type: 'warning', title: 'Thothcraft remote access',
        message: 'Remote access is not ready', detail: result.error, buttons: ['OK'] })
    }
    remoteAccessLog('remote access provisioning result', result)
    return result
  })
}
