'use client';

import { useEffect, useRef, useState } from 'react';
import Link from 'next/link';
import { useAuth } from '@/contexts/AuthContext';
import { edgeRequest, parseState, parseTimeline, parseTasks, stepKey, pendingTurn, type ThothState, type Timeline, type Task, type Minute } from '@/lib/thoth-workspace';
import CellLogo from '@/components/CellLogo';

type View = 'assistant' | 'timeline' | 'tasks';
const LABELS = { assistant: 'Thoth', timeline: 'Timeline', tasks: 'Tasks' };
const BLOCK = 'rounded-xl border border-slate-200 bg-white p-4';
const BTN = 'rounded-md border border-slate-300 px-3 py-2 text-sm font-medium disabled:opacity-40';

export default function ThothWorkspace({ view }: { view: View }) {
  const { user } = useAuth();
  if (!user) return <p role="status">Sign in to access your workspace.</p>;
  return <OwnerWorkspace key={JSON.stringify([user.userId, user.username, user.token])} token={user.token} view={view}/>;
}

function OwnerWorkspace({ view, token }: { view: View; token: string }) {
  const [state, setState] = useState<ThothState | null>(null);
  const [timeline, setTimeline] = useState<Timeline | null>(null);
  const [tasks, setTasks] = useState<Task[] | null>(null);
  const [error, setError] = useState('');
  const [actionError, setActionError] = useState('');
  const [selectedTask, selectTask] = useState<string | null>(null);
  useEffect(() => { if (view === 'tasks') selectTask(new URLSearchParams(window.location.search).get('task')); }, [view]);
  const [input, setInput] = useState('');
  const [busy, setBusy] = useState(false);
  const [range, setRange] = useState(60);
  const [selection, setSelection] = useState<string | null>(null);
  const [revision, setRevision] = useState(0);
  const [updated, setUpdated] = useState(false);
  const [answer, setAnswer] = useState<Record<string, string>>({});
  const inFlight = useRef(false);
  const lifecycle = useRef<AbortController | null>(null);
  const pending = useRef<{ text: string; id: string } | null>(null);
  useEffect(() => {
    const controller = new AbortController();
    lifecycle.current = controller;
    return () => controller.abort();
  }, []);

  useEffect(() => {
    let active = true, pending = false;
    const controller = new AbortController();
    const load = async () => {
      if (!active || pending) return;
      pending = true;
      try {
        const status = parseState(await edgeRequest('thoth/state', token, { signal: controller.signal }));
        if (view === 'timeline') {
          const data = parseTimeline(await edgeRequest('local/timeline?minutes=' + range, token, { signal: controller.signal }));
          if (active) setTimeline(data);
        } else if (view === 'tasks') {
          const data = parseTasks(await edgeRequest('thoth/tasks', token, { signal: controller.signal }));
          if (active) setTasks(data);
        }
        if (active) { setState(status); setError(''); setUpdated(true); }
      } catch (e) {
        if (active) {
          setState(null); setTimeline(null); setTasks(null);
          setError(e instanceof Error ? e.message : 'Edge Brain unavailable.');
        }
      } finally { pending = false; }
    };
    void load();
    const interval = window.setInterval(load, 4000);
    return () => { active = false; controller.abort(); window.clearInterval(interval); };
  }, [token, view, range, revision]);

  async function mutate(path: string, body: object, onSuccess?: () => void) {
    const signal = lifecycle.current?.signal;
    if (!state || inFlight.current || !signal || signal.aborted) return;
    inFlight.current = true;
    setBusy(true); setActionError('');
    try {
      await edgeRequest(path, token, { method: 'POST', body: JSON.stringify(body), signal });
      if (!signal.aborted) {
        onSuccess?.();
        setRevision(n => n + 1);
      }
    } catch (e) {
      if (!signal.aborted) setActionError(e instanceof Error ? e.message : 'Request failed');
    } finally {
      inFlight.current = false;
      if (!signal.aborted) setBusy(false);
    }
  }

  function send() {
    const text = input.trim();
    if (!text) return;
    if (inFlight.current) return;
    if (view === 'assistant') {
      pending.current = pendingTurn(pending.current, text, () => crypto.randomUUID());
      void mutate('thoth/chat', { turn_id: pending.current.id, source: 'hub', text }, () => {
        pending.current = null;
        setInput('');
      });
    }
    if (view === 'tasks') {
      if (selectedTask) void mutate('thoth/tasks/' + encodeURIComponent(selectedTask) + '/control', {action:'augment',text}, () => setInput(''));
      else void mutate('thoth/tasks', { source: 'hub', text, autostart:false }, () => setInput(''));
    }
  }

  const minute = timeline?.minutes.find(m => m.minute === selection);
  const connected = !!state && !error;
  return <div className="mx-auto min-w-0 max-w-6xl space-y-5 text-slate-900" style={{ overflowWrap: "anywhere" }}>
    <header className="flex flex-wrap items-center justify-between gap-4">
      <div className="flex items-center gap-3"><CellLogo size={38}/><div><h1 className="text-2xl font-semibold">{LABELS[view]}</h1><p className="text-sm text-slate-500">Edge Brain · shared workspace</p></div></div>
      <div className="flex items-center gap-4"><Link href="/settings">Settings</Link></div>
      <div role="status" className="flex items-center gap-2 text-sm"><span className={'h-2.5 w-2.5 rounded-full ' + (connected ? 'bg-emerald-500' : 'bg-slate-400')}/>{connected ? state.presence : error ? 'Disconnected' : 'Connecting'}</div>
    </header>
    {error && <div role="alert" className={BLOCK}><p>{error}</p><button className={BTN + ' mt-3'} onClick={() => setRevision(n => n + 1)}>Reconnect</button><div className="mt-4 flex flex-wrap gap-4 text-sm underline"><Link href="/devices">Devices</Link><Link href="/spaces">Spaces</Link><Link href="/context">Cloud context</Link></div></div>}
    {!updated && !error && <p role="status">Connecting to Edge Brain…</p>}
    {actionError && <p role="alert" className="text-red-700">{actionError}</p>}
    {connected && view === 'assistant' && <>
      <section aria-label="Shared conversation" className={BLOCK + ' min-h-64 space-y-4'}>
        {!state.turns.length && <p className="text-slate-500">No conversation yet.</p>}
        {state.turns.map(turn => <article key={turn.turn_id} className="space-y-2 border-b border-slate-100 pb-4">
          <div className="ml-auto max-w-[85%] whitespace-pre-wrap rounded-lg bg-slate-100 p-3">{turn.question}<small className="mt-1 block text-slate-500">{turn.source}</small></div>
          <div className="whitespace-pre-wrap"><b className="text-xs">Thoth</b><p>{turn.answer || turn.status}</p>{turn.task_id && <Link className="font-medium underline" href={'/tasks?task='+encodeURIComponent(turn.task_id)}>Open task →</Link>}</div>
          {['queued','streaming'].includes(turn.status) && <button disabled={busy} className={BTN} onClick={() => void mutate('thoth/interrupt', { turn_id: turn.turn_id })}>Stop</button>}
        </article>)}
      </section>
    </>}
    {connected && view === 'timeline' && <section className={BLOCK}>
      <div className="flex flex-wrap items-center justify-between gap-2"><h2 className="font-semibold">Minute timeline</h2><div className="flex gap-1">{[60,360,1440].map(n => <button key={n} aria-pressed={range === n} className={BTN + (range === n ? ' bg-slate-100' : '')} onClick={() => { setRange(n); setSelection(null); }}>{n/60}h</button>)}</div></div>
      <div className="mt-4 flex flex-wrap gap-1" aria-label="Minutes">
        {timeline?.minutes.map((m: Minute) => <button key={m.minute} title={new Date(m.minute).toLocaleString() + ': ' + m.status + ', ' + m.observation_count + ' observations'} aria-label={new Date(m.minute).toLocaleString() + ', ' + m.status} aria-pressed={selection === m.minute} onClick={() => setSelection(m.minute)} className={'h-4 w-3 rounded-sm border ' + (m.status === 'observed' ? 'bg-emerald-400 border-emerald-500' : m.status === 'missing' ? 'bg-amber-300 border-amber-400' : 'bg-slate-100 border-slate-200')}/>)}
      </div>
      <p className="my-3 text-xs text-slate-500">Green: observed · amber: missing · gray: untracked</p>
      {timeline?.truncated && <p className="text-sm">Some observations were truncated by Edge Brain.</p>}
      {!timeline?.minutes.length && <p>No minutes returned.</p>}
      {minute && <div className="mt-4 border-t pt-4"><h3 className="font-medium">{new Date(minute.minute).toLocaleString()}</h3>{minute.observations.length ? minute.observations.map((o,i) => <article key={o.id + ':' + i} className="border-b py-2"><small className="text-slate-500">{o.kind} · {o.device}</small><p>{o.label}</p>{o.detail && <p className="text-sm">{o.detail}</p>}</article>) : <p>No observations for this minute.</p>}</div>}
      <h3 className="mt-5 font-semibold">Context reports</h3>{timeline?.reports.map(r => <article key={r.start} className="border-b py-2"><small>{new Date(r.start).toLocaleString()} · {r.status}</small><p>{r.summary}</p></article>)}
    </section>}
    {connected && view === 'tasks' && <section className="space-y-3">
      {!tasks?.length && <p className={BLOCK}>No tasks yet.</p>}
      {selectedTask && <button className={BTN} onClick={()=>{selectTask(null); setInput('');window.history.replaceState(null,'','/tasks');}}>← All tasks</button>}
      {selectedTask && tasks && !tasks.some(t=>t.id===selectedTask) && <p>This task is outside the recent queue.</p>}
      {!selectedTask && tasks?.map(task => <button key={task.id} className={BLOCK+' flex w-full justify-between gap-4 text-left'} onClick={()=>{setInput('');selectTask(task.id);window.history.replaceState(null,'','/tasks?task='+encodeURIComponent(task.id));}}><strong>{task.title}</strong><span>{task.status.replaceAll('_',' ')}</span></button>)}
      {tasks?.filter(t=>t.id===selectedTask).map(task => <article className={BLOCK + ' space-y-3'} key={task.id}>
        <div className="flex flex-wrap items-center justify-between gap-3"><h2 className="font-semibold">{task.title}</h2><span className="text-sm">{task.status} · {task.progress?.done ?? 0}/{task.progress?.total ?? 0}</span></div>
        {task.notes?.map((n,i)=><p key={i} className="ml-auto w-fit whitespace-pre-wrap rounded-xl bg-slate-100 p-3">{n.text}</p>)}
        {task.error && <p className="text-red-700">{task.error}</p>}
        <ol className="space-y-2 border-l-2 border-slate-200 pl-4">
          {task.steps?.map(step => <li key={step.id} className="rounded-md border p-3">
            <div className="flex justify-between gap-2"><b>{step.title}</b><span className="text-sm">{step.status}</span></div>
            {step.needs?.length > 0 && <small>Depends on: {step.needs.map(id => task.steps.find(s => s.id === id)?.title || id).join(', ')}</small>}
            <p className="whitespace-pre-wrap text-sm">{step.progress || step.output}</p>
            {Object.entries(step.spec ?? {}).filter(([k,v])=>!k.startsWith('_') && typeof v==='string').map(([key,v])=>
              <div key={key} className="my-2"><span className="text-sm text-slate-600">{key}</span>
              {!task.legacy && step.status==='pending' && ['pending_approval','waiting','paused'].includes(task.status) ?
              <form key={String(v)} onSubmit={e=>{e.preventDefault();const value=new FormData(e.currentTarget).get('field');void mutate('thoth/tasks/'+encodeURIComponent(task.id)+'/control',{action:'modify',text:JSON.stringify({steps:{[step.id]:{[key]:value}}})});}}>
                <textarea name="field" aria-label={'Edit '+key} defaultValue={String(v)} className="w-full rounded border p-2"/><button className={BTN} disabled={busy}>Save step</button>
              </form>:<p className="whitespace-pre-wrap">{String(v)}</p>}</div>)}
            {!task.legacy && step.status === 'waiting' && step.ask && <div className="mt-2 space-y-2"><p>{step.ask}</p>
              {['agent','desktop'].includes(step.kind) && <><input className="w-full rounded border p-2" aria-label="Answer to task" value={answer[stepKey(task.id, step.id)] || ''} onChange={e => setAnswer(prev => ({...prev, [stepKey(task.id, step.id)]: e.target.value}))}/>
              <button disabled={busy || !answer[stepKey(task.id, step.id)]?.trim()} className={BTN} onClick={() => void mutate('thoth/tasks/' + encodeURIComponent(task.id) + '/control', { action: 'answer', step: step.id, text: answer[stepKey(task.id, step.id)] }, () => setAnswer(prev => ({...prev, [stepKey(task.id, step.id)]: ''})))}>Answer</button></>}
              {step.kind === 'integration' && <p className="text-sm text-slate-500">Connect the requested account in the desktop app. Thoth will verify the connection.</p>}
              {step.kind === 'approve' && <><button disabled={busy} className={BTN} onClick={() => void mutate('thoth/tasks/' + encodeURIComponent(task.id) + '/control', {action:'approve', step:step.id, approve:true})}>Approve</button> <button disabled={busy} className={BTN} onClick={() => void mutate('thoth/tasks/' + encodeURIComponent(task.id) + '/control', {action:'approve', step:step.id, approve:false})}>Decline</button></>}
            </div>}
          </li>)}
        </ol>
        {!task.legacy && <div className="flex flex-wrap gap-2">{(task.status === 'pending_approval' ? ['launch','stop'] : task.status === 'paused' ? ['resume','stop'] : ['queued','running','waiting'].includes(task.status) ? ['pause','stop'] : task.status === 'failed' ? ['retry'] : []).map(action => <button key={action} disabled={busy} className={BTN} onClick={() => void mutate('thoth/tasks/' + encodeURIComponent(task.id) + '/control', {action})}>{action === 'launch' ? 'Approve and run' : action === 'stop' ? 'Cancel' : action}</button>)}</div>}
      </article>)}
    </section>}
    {view !== 'timeline' && <form className={BLOCK + ' flex gap-2'} onSubmit={e => { e.preventDefault(); send(); }}>
      <textarea aria-label={view === 'tasks' ? 'Describe a task' : 'Message Thoth'} className="min-w-0 flex-1 rounded-md border p-3 text-sm" placeholder={view === 'tasks' ? selectedTask ? 'Add instructions…' : 'Describe a task…' : 'Message Thoth…'} value={input} maxLength={8000} disabled={!connected || busy} onChange={e => setInput(e.target.value)}/>
      <button disabled={!connected || busy || !input.trim()} className={BTN + ' self-end'}>{busy ? 'Sending…' : view === 'tasks' && !selectedTask ? 'Create task' : 'Send'}</button>
    </form>}
  </div>;
}
