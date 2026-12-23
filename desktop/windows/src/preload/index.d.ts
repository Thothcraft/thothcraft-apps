import { ElectronAPI } from '@electron-toolkit/preload'
import type { OmiBridgeApi, OmiOverlayApi, OmiBarApi, OmiGlowApi } from '../shared/types'

declare global {
  interface Window {
    roomRelay: { set(on: boolean): Promise<boolean>; listen(cb: (s: string) => void): () => void }
    electron: ElectronAPI
    omi: OmiBridgeApi
    omiOverlay: OmiOverlayApi
    omiBar: OmiBarApi
    omiGlow: OmiGlowApi
  }
}
