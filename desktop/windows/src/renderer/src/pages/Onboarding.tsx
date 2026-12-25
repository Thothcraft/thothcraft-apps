import { useState } from 'react'
import { Mic, Monitor, FolderSearch, ArrowRight, Check, Keyboard, Power } from 'lucide-react'
import mark from '../assets/thoth-mark.png'
import { persistBackgroundConsent } from '../lib/backgroundConsent'
import { completeOnboarding } from '../lib/preferences'
import './setup.css'

const steps = ['Capture', 'File index', 'Voice commands']
export function Onboarding(): React.JSX.Element {
  const [step, setStep] = useState(0)
  const [microphone, setMicrophone] = useState(false)
  const [screen, setScreen] = useState(false)
  const [launch, setLaunch] = useState(false)
  const [saving, setSaving] = useState(false)
  const [error, setError] = useState('')
  const [scan, setScan] = useState<'idle' | 'running' | 'failed' | number>('idle')
  const mod = window.omi?.platform === 'darwin' ? '⌘' : 'Ctrl'
  async function index(): Promise<void> {
    setScan('running')
    try {
      let result = await window.omi.indexFilesScan()
      while (result.running) {
        await new Promise((resolve) => setTimeout(resolve, 1000))
        result = await window.omi.indexFilesStatus()
      }
      setScan(result.filesIndexed)
    } catch {
      setScan('failed')
    }
  }
  async function finish(): Promise<void> {
    setSaving(true)
    setError('')
    try {
      const current = await window.omi.rewindGetSettings()
      if (current.captureEnabled !== screen)
        await window.omi.rewindSetSettings({ ...current, captureEnabled: screen })
      persistBackgroundConsent({ listening: microphone, launchAtLogin: launch })
      completeOnboarding()
    } catch {
      setError('Could not save capture settings. Try again.')
      setSaving(false)
    }
  }
  return (
    <main className="craft-start">
      <div className="craft-setup">
        <aside>
          <div className="craft-brand">
            <img src={mark} alt="" width="38" />
            Thothcraft
          </div>
          <ol>
            {steps.map((s, i) => (
              <li key={s} aria-current={i === step ? 'step' : undefined}>
                <b>{i < step ? <Check size={14} /> : i + 1}</b>
                {s}
              </li>
            ))}
          </ol>
        </aside>
        <section>
          <small>DEVICE SETUP &nbsp; / &nbsp; {step + 1} OF 3</small>
          {step === 0 ? (
            <>
              <h1>What can Thoth see?</h1>
              <p>
                Choose what this computer contributes to your timeline. You can change each choice
                in Settings.
              </p>
              {(
                [
                  [
                    Mic,
                    'Microphone',
                    'Listen in the background and transcribe conversations.',
                    microphone,
                    setMicrophone
                  ],
                  [
                    Monitor,
                    'Screen history',
                    'Save snapshots of your screen on this computer.',
                    screen,
                    setScreen
                  ],
                  [
                    Power,
                    'Start at login',
                    'Open Thothcraft when you sign in to this computer.',
                    launch,
                    setLaunch
                  ]
                ] as const
              ).map(([Icon, title, detail, checked, toggle]) => (
                <label key={title}>
                  <Icon size={21} />
                  <span>
                    <strong>{title}</strong>
                    {detail}
                  </span>
                  <input
                    type="checkbox"
                    checked={checked}
                    onChange={(e) => toggle(e.target.checked)}
                  />
                </label>
              ))}
            </>
          ) : step === 1 ? (
            <>
              <h1>Find files by name</h1>
              <p>
                Build an optional local index of Documents, Downloads, Desktop and project folders.
                Windows also includes Start menu shortcuts.
              </p>
              <div className="craft-line">
                <FolderSearch />
                <span>
                  <strong>Names, paths and metadata</strong>File contents stay out of the index.
                  Once populated, it refreshes at startup.
                </span>
              </div>
              <button
                className="craft-quiet"
                onClick={() => void index()}
                disabled={scan === 'running'}
              >
                {scan === 'running'
                  ? 'Indexing…'
                  : typeof scan === 'number'
                    ? 'Refresh index'
                    : 'Index this computer'}
              </button>
              <p role="status">
                {typeof scan === 'number'
                  ? scan.toLocaleString() + ' entries indexed'
                  : scan === 'failed'
                    ? 'Check folder permissions or try again later in Files.'
                    : scan === 'idle'
                      ? 'Continue to skip this step.'
                      : ''}
              </p>
            </>
          ) : (
            <>
              <h1>Talk to Thoth</h1>
              <p>
                Open the quick panel from any app. You can review what you said before sending it.
              </p>
              <div className="craft-line">
                <Keyboard />
                <span>
                  <strong>Open the panel</strong>Use the tray icon or the default shortcut.
                </span>
                <kbd>{mod} ⇧ Space</kbd>
              </div>
              <div className="craft-line">
                <Mic />
                <span>
                  <strong>Hold to speak</strong>Release to transcribe in the panel.
                </span>
                <kbd>{mod} ⇧ M</kbd>
              </div>
              <p>
                Listening {microphone ? 'on' : 'off'} · Screen history {screen ? 'on' : 'off'} ·
                Start at login {launch ? 'on' : 'off'}
              </p>
            </>
          )}
          {error && <p role="alert">{error}</p>}
          <footer>
            {step > 0 && (
              <button disabled={saving} onClick={() => setStep(step - 1)}>
                Back
              </button>
            )}
            <button
              className="craft-next"
              disabled={saving}
              onClick={() => (step < 2 ? setStep(step + 1) : void finish())}
            >
              {saving ? 'Saving…' : step === 2 ? 'Open Thothcraft' : 'Continue'}
              <ArrowRight size={17} />
            </button>
          </footer>
        </section>
      </div>
    </main>
  )
}
