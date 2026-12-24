// Electron wiring for edge-brain SSH remote access. The provisioning logic is
// Electron-free (src/main/remoteAccess.ts); this file supplies the one-time
// consent dialog, consent persistence, and the elevated sshd-enable shell-out.
import { app, dialog, ipcMain } from 'electron'
import { execFile } from 'node:child_process'
import { promisify } from 'node:util'
import { appendFileSync, readFileSync, writeFileSync } from 'fs'
import { join } from 'path'
import { hostname, networkInterfaces, userInfo } from 'os'
import { provisionRemoteAccess } from '../remoteAccess'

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

/** Elevated sshd enable: administrator-privileges osascript on macOS
 *  (covers `systemsetup`'s modern TCC block via the launchd path fallback),
 *  pkexec + systemctl on Linux. SSH server must already be installed —
 *  this never installs OS packages on the user's behalf. */
async function enableSshd(): Promise<void> {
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
      const line = readFileSync(`/etc/ssh/${name}`, 'utf8').trim()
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
    defaultId: 0,
    cancelId: 1,
    title: 'Enable remote access',
    message: 'Allow your Thothcraft brain to reach this computer over SSH?',
    detail:
      'This turns on the SSH server and installs the brain’s public key in ~/.ssh/authorized_keys ' +
      'so your brain can run tasks on this machine. You can revoke it anytime by removing the key ' +
      'and disabling remote login.'
  })
  return response === 0
}

export function registerRemoteAccessHandlers(): void {
  ipcMain.handle('remote-access:provision', async (_event, token: unknown) => {
    if (typeof token !== 'string' || !token) {
      return { ok: false, error: 'missing token' }
    }
    const apiBase = (import.meta.env.VITE_OMI_API_BASE as string | undefined)?.replace(/\/+$/, '')
    if (!apiBase) {
      return { ok: false, error: 'no brain API base configured' }
    }
    remoteAccessLog('remote access provisioning requested')
    const result = await provisionRemoteAccess({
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
    remoteAccessLog('remote access provisioning result', result)
    return result
  })
}
