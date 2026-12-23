import { nativeImage, nativeTheme, type NativeImage } from 'electron'
import type { ThothTrayIcon } from '../shared/thothTray'
import ready_dark_22 from '../../resources/tray/thoth/ready-dark-22.png?asset'
import ready_dark_44 from '../../resources/tray/thoth/ready-dark-44.png?asset'
import ready_light_22 from '../../resources/tray/thoth/ready-light-22.png?asset'
import ready_light_44 from '../../resources/tray/thoth/ready-light-44.png?asset'
import ready_template_22 from '../../resources/tray/thoth/ready-template-22.png?asset'
import ready_template_44 from '../../resources/tray/thoth/ready-template-44.png?asset'
import working_dark_22 from '../../resources/tray/thoth/working-dark-22.png?asset'
import working_dark_44 from '../../resources/tray/thoth/working-dark-44.png?asset'
import working_light_22 from '../../resources/tray/thoth/working-light-22.png?asset'
import working_light_44 from '../../resources/tray/thoth/working-light-44.png?asset'
import working_template_22 from '../../resources/tray/thoth/working-template-22.png?asset'
import working_template_44 from '../../resources/tray/thoth/working-template-44.png?asset'
import attention_dark_22 from '../../resources/tray/thoth/attention-dark-22.png?asset'
import attention_dark_44 from '../../resources/tray/thoth/attention-dark-44.png?asset'
import attention_light_22 from '../../resources/tray/thoth/attention-light-22.png?asset'
import attention_light_44 from '../../resources/tray/thoth/attention-light-44.png?asset'
import attention_template_22 from '../../resources/tray/thoth/attention-template-22.png?asset'
import attention_template_44 from '../../resources/tray/thoth/attention-template-44.png?asset'
import paused_dark_22 from '../../resources/tray/thoth/paused-dark-22.png?asset'
import paused_dark_44 from '../../resources/tray/thoth/paused-dark-44.png?asset'
import paused_light_22 from '../../resources/tray/thoth/paused-light-22.png?asset'
import paused_light_44 from '../../resources/tray/thoth/paused-light-44.png?asset'
import paused_template_22 from '../../resources/tray/thoth/paused-template-22.png?asset'
import paused_template_44 from '../../resources/tray/thoth/paused-template-44.png?asset'
import offline_dark_22 from '../../resources/tray/thoth/offline-dark-22.png?asset'
import offline_dark_44 from '../../resources/tray/thoth/offline-dark-44.png?asset'
import offline_light_22 from '../../resources/tray/thoth/offline-light-22.png?asset'
import offline_light_44 from '../../resources/tray/thoth/offline-light-44.png?asset'
import offline_template_22 from '../../resources/tray/thoth/offline-template-22.png?asset'
import offline_template_44 from '../../resources/tray/thoth/offline-template-44.png?asset'
import limited_dark_22 from '../../resources/tray/thoth/limited-dark-22.png?asset'
import limited_dark_44 from '../../resources/tray/thoth/limited-dark-44.png?asset'
import limited_light_22 from '../../resources/tray/thoth/limited-light-22.png?asset'
import limited_light_44 from '../../resources/tray/thoth/limited-light-44.png?asset'
import limited_template_22 from '../../resources/tray/thoth/limited-template-22.png?asset'
import limited_template_44 from '../../resources/tray/thoth/limited-template-44.png?asset'
const images = {
  ready: {
    dark: [ready_dark_22, ready_dark_44],
    light: [ready_light_22, ready_light_44],
    template: [ready_template_22, ready_template_44]
  },
  working: {
    dark: [working_dark_22, working_dark_44],
    light: [working_light_22, working_light_44],
    template: [working_template_22, working_template_44]
  },
  attention: {
    dark: [attention_dark_22, attention_dark_44],
    light: [attention_light_22, attention_light_44],
    template: [attention_template_22, attention_template_44]
  },
  paused: {
    dark: [paused_dark_22, paused_dark_44],
    light: [paused_light_22, paused_light_44],
    template: [paused_template_22, paused_template_44]
  },
  offline: {
    dark: [offline_dark_22, offline_dark_44],
    light: [offline_light_22, offline_light_44],
    template: [offline_template_22, offline_template_44]
  },
  limited: {
    dark: [limited_dark_22, limited_dark_44],
    light: [limited_light_22, limited_light_44],
    template: [limited_template_22, limited_template_44]
  }
}
const cache = new Map<string, NativeImage>()
export function thothNativeIcon(state: ThothTrayIcon): NativeImage {
  const theme =
    process.platform === 'darwin' ? 'template' : nativeTheme.shouldUseDarkColors ? 'dark' : 'light'
  const key = state + theme
  const cached = cache.get(key)
  if (cached) return cached
  const [normal, high] = images[state][theme]
  const image = nativeImage.createEmpty()
  image.addRepresentation({ scaleFactor: 1, buffer: nativeImage.createFromPath(normal).toPNG() })
  image.addRepresentation({ scaleFactor: 2, buffer: nativeImage.createFromPath(high).toPNG() })
  image.setTemplateImage(theme === 'template')
  cache.set(key, image)
  return image
}
