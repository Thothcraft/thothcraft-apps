import {
  Settings as SettingsIcon,
  History,
  ShieldCheck,
  CircleUserRound,
  SlidersHorizontal,
  Brain,
  Bot,
  AudioLines,
  CreditCard,
  Keyboard,
  Bell,
  Info,
  type LucideIcon
} from 'lucide-react'

export type SettingsTabId =
  | 'general'
  | 'memories'
  | 'agents'
  | 'transcription'
  | 'rewind'
  | 'notifications'
  | 'privacy'
  | 'account'
  | 'plan-usage'
  | 'shortcuts'
  | 'advanced'
  | 'about'

// Tabs whose entire surface is cloud-backed and dead in edge builds:
// - notifications: only configures proactive assistants (Focus/memory extraction/
//   glow), all of which are edge-gated off in main.
// - plan-usage: subscription/billing/checkout is hosted-side only.
const IS_EDGE = import.meta.env.VITE_THOTHCRAFT_EDGE === '1'
const EDGE_HIDDEN_TABS = new Set<SettingsTabId>(['notifications', 'plan-usage'])

export const SETTINGS_TABS: { id: SettingsTabId; label: string; Icon: LucideIcon }[] = [
  { id: 'general', label: 'General', Icon: SettingsIcon },
  { id: 'memories', label: 'Memories', Icon: Brain },
  { id: 'agents', label: 'Agents', Icon: Bot },
  { id: 'transcription', label: 'Transcription', Icon: AudioLines },
  { id: 'rewind', label: 'Rewind', Icon: History },
  { id: 'notifications', label: 'Notifications', Icon: Bell },
  { id: 'privacy', label: 'Privacy', Icon: ShieldCheck },
  { id: 'account', label: 'Account', Icon: CircleUserRound },
  { id: 'plan-usage', label: 'Plan & Usage', Icon: CreditCard },
  { id: 'shortcuts', label: 'Shortcuts', Icon: Keyboard },
  { id: 'advanced', label: 'Advanced', Icon: SlidersHorizontal },
  { id: 'about', label: 'About', Icon: Info }
]

// The rail and the panel map both render from this — hidden tabs get neither an
// entry nor a mounted panel, so their dead IPC calls never fire.
export const VISIBLE_SETTINGS_TABS = IS_EDGE
  ? SETTINGS_TABS.filter((t) => !EDGE_HIDDEN_TABS.has(t.id))
  : SETTINGS_TABS
