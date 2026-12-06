// Collects explicit capture choices before opening the Thothcraft workspace.
import { useState } from 'react'
import logo from '../assets/thothcraft-logo.png'
import { persistBackgroundConsent } from '../lib/backgroundConsent'
import { completeOnboarding } from '../lib/preferences'

export function Onboarding(): React.JSX.Element {
  const [microphone, setMicrophone] = useState(false)
  const [screen, setScreen] = useState(false)
  const [saving, setSaving] = useState(false)
  const [error, setError] = useState('')

  async function finish(): Promise<void> {
    setSaving(true)
    setError('')
    try {
      const current = await window.omi.rewindGetSettings()
      if (current.captureEnabled !== screen) {
        await window.omi.rewindSetSettings({ ...current, captureEnabled: screen })
      }
      persistBackgroundConsent({ listening: microphone, launchAtLogin: false })
      completeOnboarding()
    } catch {
      setError('Could not save capture settings. Try again.')
      setSaving(false)
    }
  }

  return (
    <main className="app-canvas flex h-full items-center justify-center overflow-y-auto p-8">
      <section className="w-full max-w-md space-y-6 rounded-2xl bg-white/[0.05] p-7">
        <img src={logo} alt="Thothcraft" className="h-10 w-auto" />
        <div className="space-y-2">
          <h1 className="text-2xl font-semibold text-white">Set up your workspace</h1>
          <p className="text-sm text-white/70">
            Choose what Thothcraft can capture. You can change these settings later.
          </p>
        </div>
        <fieldset disabled={saving} className="space-y-4">
          <label className="flex items-start gap-3 text-sm text-white">
            <input
              type="checkbox"
              checked={microphone}
              onChange={(event) => setMicrophone(event.target.checked)}
            />
            <span>
              <strong>Microphone</strong>
              <br />
              <span className="text-white/65">Transcribe voice and meetings on your Brain.</span>
            </span>
          </label>
          <label className="flex items-start gap-3 text-sm text-white">
            <input
              type="checkbox"
              checked={screen}
              onChange={(event) => setScreen(event.target.checked)}
            />
            <span>
              <strong>Screen history</strong>
              <br />
              <span className="text-white/65">Save screen context on this computer.</span>
            </span>
          </label>
        </fieldset>
        {error && (
          <p role="alert" className="text-sm text-red-300">
            {error}
          </p>
        )}
        <button
          type="button"
          disabled={saving}
          onClick={() => void finish()}
          className="rounded-lg bg-white px-4 py-2 font-medium text-black disabled:opacity-50"
        >
          {saving ? 'Saving…' : 'Open Thothcraft'}
        </button>
      </section>
    </main>
  )
}
