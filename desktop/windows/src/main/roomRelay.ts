import { app, ipcMain, BrowserWindow } from 'electron'
import { spawn, type ChildProcess } from 'node:child_process'
import { join } from 'node:path'
import { createInterface } from 'node:readline'

export function registerRoomRelay(main: () => BrowserWindow | null): void {
  let child: ChildProcess | undefined
  const stop = (): void => {
    child?.kill()
    child = undefined
  }
  app.on('before-quit', stop)
  ipcMain.handle('room:relay', (event, on: boolean) => {
    if (event.sender !== main()?.webContents || process.platform !== 'linux') return false
    stop()
    if (!on) return true
    const file = app.isPackaged
      ? join(process.resourcesPath, 'room-relay.py')
      : join(app.getAppPath(), 'room-relay.py')
    const proc = spawn('/usr/bin/python3', ['-I', file], { stdio: ['ignore', 'pipe', 'inherit'] })
    child = proc
    const notify = (line: string): void => {
      if (child === proc && !event.sender.isDestroyed()) event.sender.send('room:signal', line)
    }
    createInterface({ input: proc.stdout }).on('line', notify)
    proc.once('error', () => notify('unavailable'))
    proc.once('exit', () => notify('stopped'))
    event.sender.once('destroyed', () => {
      if (child === proc) stop()
    })
    return true
  })
}
