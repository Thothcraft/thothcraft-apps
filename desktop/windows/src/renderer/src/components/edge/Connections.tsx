import { useEffect, useRef, useState } from 'react'
import { omiApi } from '../../lib/apiClient'
import { connectGoogleDrive } from '../../lib/thothTasks'

type Link = {name:string;url:string}
type Provider = {id:string;title:string;description:string;accounts:string[];active:string;configured:boolean;local:boolean;services:Link[];collections?:{id:string;name:string}[]}
type Response = {providers?: Provider[];items?: Link[];state?:string;url?:string;code?:string;interval?:number;connected?:boolean}
const base='/v1/thoth/integrations'

export function Connections():React.JSX.Element {
  const [providers,setProviders]=useState<Provider[]>([])
  const [selected,select]=useState('')
  const [items,setItems]=useState<Link[]>()
  const [auth,setAuth]=useState<Response>()
  const [busy,setBusy]=useState(false)
  const [error,setError]=useState('')
  const generation=useRef(0)
  const provider=providers.find(p=>p.id===selected)
  const refresh=async ():Promise<void>=>{
    const data=(await omiApi.get<Response>(base)).data
    setProviders(data.providers??[])
    setItems(undefined)
  }
  useEffect(()=>{
    void refresh().catch(()=>setError('Could not reach your Brain.'))
    return ()=>{ generation.current++ }
  },[])
  const run=async(action:string,account?:string,collection?:string):Promise<void>=>{
    if(!provider||busy)return
    if(action==='remove'&&!window.confirm('Disconnect '+account+'?'))return
    const id=++generation.current
    setBusy(true);setError('')
    const post=async(op:string,state?:string):Promise<Response>=>
      (await omiApi.post<Response>(base+'/'+provider.id,{action:op,account,state,collection})).data
    try{
      if(action==='refresh'){await refresh();return}
      if(action==='resources'){
        setItems(undefined)
        const rows=await post(action)
        if(id===generation.current)setItems(rows.items)
        return
      }
      if(action==='start'&&provider.id==='google')await connectGoogleDrive()
      else if(action==='start'){
        const start=await post('start')
        if(!start.state||!start.url?.startsWith('https://'))throw Error()
        setAuth(start)
        let interval=start.interval??5
        while(id===generation.current){
          await new Promise(resolve=>setTimeout(resolve,Math.max(5,interval)*1000))
          if(id!==generation.current)return
          const next=await post('poll',start.state)
          if(next.connected)break
          interval=next.interval??interval
        }
      } else await post(action)
      if(id===generation.current)await refresh()
    }catch{setError('Could not complete the request. Check access and try again.')}
    finally{if(id===generation.current){setBusy(false);setAuth(undefined)}}
  }
  const open = async (url: string): Promise<void> => {
    setError('')
    try {
      const opened = url.startsWith('https://')
        ? await window.omi.openExternalUrl(url)
        : provider?.id === 'obsidian' && await window.omi.openThothNote(url)
      if (!opened) throw Error()
    } catch { setError('Could not open this item. Check that the app and folder are available.') }
  }
  const links=(rows:Link[]):React.JSX.Element=><div className="flex flex-wrap gap-2">{rows.map((row,i)=>
    (row.url.startsWith('https://') || (provider?.id==='obsidian' && row.url.startsWith('obsidian://open?')))?<button className="tc-btn" key={i} onClick={()=>void open(row.url)}>{row.name}</button>:<span key={i}>{row.name}</span>)}</div>
  return <section className="tc-stack" aria-label="Account connections">
    {error&&<p role="alert">{error}</p>}
    {!provider?providers.map(p=><button key={p.id} className="tc-btn justify-between" onClick={()=>{select(p.id);setError('')}}>
      <strong>{p.title}</strong><span>{p.active||(!p.configured?'Setup required':p.local?'Select folder':'Not connected')}</span>
    </button>):<>
      <div className="tc-row"><button className="tc-btn" onClick={()=>{generation.current++;setBusy(false);setItems(undefined);setAuth(undefined);setError('');select('')}}>‹ All integrations</button><strong>{provider.title}</strong><button disabled={busy} className="tc-btn" onClick={()=>void run('refresh')}>Refresh</button></div>
      <p>{provider.description}</p>
      {provider.local&&!provider.accounts.length&&<p>No matching folders found.</p>}
      {provider.accounts.map(a=><div className="tc-row" key={a}>
        <button disabled={busy} className="tc-btn" aria-pressed={provider.active===a} onClick={()=>void run('select',a)}>{provider.active===a?'✓ ':''}{a}</button>
        {(!provider.local||provider.active===a)&&<button disabled={busy} className="tc-btn" onClick={()=>void run('remove',a)}>Disconnect</button>}
      </div>)}
      {!provider.local&&(provider.configured?<button className="tc-btn" disabled={busy} onClick={()=>void run('start')}>Add account</button>:<p>Configure the OAuth client on your Brain to connect an account.</p>)}
      {auth?.url&&<div className="tc-row"><code>{auth.code}</code>{links([{url:auth.url,name:'Enter code in browser'}])}</div>}
      {provider.active&&<>
        <strong>Browse in Thothcraft</strong>
        <div className="flex flex-wrap gap-2">
          {(provider.collections??[{id:'files',name:'Browse files'}]).map(c=>
            <button key={c.id} disabled={busy} className="tc-btn" onClick={()=>void run('resources',provider.active,c.id)}>{c.name}</button>)}
        </div>
      </>}
      {items&&(items.length?links(items):<p>No items found.</p>)}
      <strong>Open in browser</strong>{links(provider.services)}
    </>}
  </section>
}
