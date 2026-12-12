'use client';

import { useEffect, useState } from 'react';
import { useRouter } from 'next/navigation';
import Link from 'next/link';
import { Box, AudioLines, Watch, Globe, Monitor, ShieldCheck } from 'lucide-react';

export default function PortalEntry() {
  const router = useRouter();
  const [ready, setReady] = useState(false);
  useEffect(() => {
    if (localStorage.getItem('auth_token')) router.replace('/home');
    else setReady(true);
  }, [router]);
  if (!ready) return <div className="min-h-screen bg-slate-950" />;

  const devices = [
    {
      title: 'Edge appliance',
      text: 'One box, one cable. Compute, radar sensing, and your whole fleet — running locally in the room.',
      icon: Box,
    },
    {
      title: 'Necklace',
      text: 'A wearable mic that turns what you hear and say into a private, searchable timeline.',
      icon: AudioLines,
    },
    {
      title: 'Watch & earbuds',
      text: 'Physical activity and ambient audio join the same timeline — steps, motion, presence.',
      icon: Watch,
    },
    {
      title: 'Browser companion',
      text: 'A Chrome/Edge extension that gives your agent eyes and hands on the web.',
      icon: Globe,
    },
    {
      title: 'Desktop app',
      text: 'Live timeline, device fleet, and agent tasks — one window on your Mac.',
      icon: Monitor,
    },
  ];

  return <main className="min-h-screen bg-slate-50 text-slate-950">
    <nav className="mx-auto flex max-w-6xl items-center justify-between px-5 py-5">
      <div className="flex items-center gap-2 font-semibold"><span className="rounded-lg bg-slate-950 px-2 py-1 text-white">T</span> Thothcraft</div>
      <Link href="/auth" className="rounded-xl bg-slate-950 px-4 py-2 text-sm font-semibold text-white">Sign in</Link>
    </nav>
    <section className="mx-auto grid min-h-[68vh] max-w-6xl items-center gap-12 px-5 py-16 lg:grid-cols-[1.2fr_.8fr]">
      <div>
        <div className="text-xs font-bold uppercase tracking-[.2em] text-cyan-700">Thothcraft</div>
        <h1 className="mt-5 max-w-4xl text-5xl font-semibold leading-[.95] tracking-[-.055em] sm:text-7xl">Your space, understood — privately.</h1>
        <p className="mt-7 max-w-2xl text-lg leading-8 text-slate-600">A small appliance that lives in the room, sees with radar instead of cameras, listens through your wearables, and runs an agent on your own hardware. Nothing leaves the room unless you say so.</p>
        <Link href="/auth" className="mt-8 inline-flex rounded-xl bg-cyan-300 px-5 py-3 font-semibold text-slate-950">Open thothHUB</Link>
      </div>
      <div className="rounded-3xl bg-slate-950 p-7 text-white shadow-2xl">
        <ShieldCheck className="h-8 w-8 text-cyan-300" />
        <div className="mt-16 text-sm text-slate-400">Everything runs on your edge</div>
        <div className="mt-1 text-4xl font-semibold">Local by default</div>
        <div className="mt-8 grid grid-cols-3 gap-2 text-center text-xs">
          <div className="rounded-xl bg-white/10 px-2 py-3">Radar presence</div>
          <div className="rounded-xl bg-white/10 px-2 py-3">Audio timeline</div>
          <div className="rounded-xl bg-white/10 px-2 py-3">Agent tasks</div>
        </div>
      </div>
    </section>
    <section className="mx-auto max-w-6xl px-5 py-16">
      <h2 className="text-3xl font-semibold tracking-tight">One system, every device</h2>
      <div className="mt-6 grid gap-4 md:grid-cols-3 lg:grid-cols-5">
        {devices.map((item) => { const Icon = item.icon; return <article key={item.title} className="rounded-2xl border border-slate-200 bg-white p-6"><Icon className="h-7 w-7 text-cyan-700" /><h2 className="mt-6 text-xl font-semibold">{item.title}</h2><p className="mt-2 leading-7 text-slate-600">{item.text}</p></article>; })}
      </div>
    </section>
    <section className="mx-auto max-w-6xl px-5 pb-24">
      <div className="rounded-3xl bg-slate-950 p-10 text-white">
        <h2 className="text-3xl font-semibold tracking-tight">Private by architecture</h2>
        <p className="mt-4 max-w-2xl leading-8 text-slate-300">Radar instead of cameras. On-device inference. One onboarding for every device. Your data stays on your appliance — the cloud is only a relay you can turn off.</p>
      </div>
    </section>
  </main>;
}
