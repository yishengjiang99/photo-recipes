// Live page of screenshots, camera state and pass/fail. Used by run.mjs, or on its own:
//   node scripts/sim-camera/gallery.mjs <output folder or a folder of them> [port]
import { createReadStream, existsSync, readdirSync, readFileSync, realpathSync, statSync } from 'node:fs'
import http from 'node:http'
import path from 'node:path'
import { fileURLToPath } from 'node:url'
import { evidence } from './lib.mjs'

function resultFiles(dir, depth = 0) {
  if (existsSync(path.join(dir, 'results.json'))) return [path.join(dir, 'results.json')]
  if (depth > 2 || !existsSync(dir)) return []
  return readdirSync(dir, { withFileTypes: true }).filter((d) => d.isDirectory()).flatMap((d) => resultFiles(path.join(dir, d.name), depth + 1))
}

/** Results of every output folder under root, with the pictures of tests that are still running. */
export function collect(root) {
  return resultFiles(root).flatMap((file) => {
    let r
    try { r = JSON.parse(readFileSync(file, 'utf8')) } catch { return [] }
    const out = path.dirname(file)
    return [{
      name: path.relative(root, out) || path.basename(out), status: r.status, source: r.source,
      runs: r.runs.map((run) => ({
        label: run.label, app: run.app,
        tests: run.tests.map((t) => {
          const dir = path.join(out, t.folder)
          const url = (f) => `/f/${path.relative(root, path.join(dir, f)).split(path.sep).map(encodeURIComponent).join('/')}?${Math.round(statSync(path.join(dir, f)).mtimeMs)}`
          const e = evidence(dir)
          return { id: t.id, status: t.status, seconds: t.seconds, messages: t.messages, snaps: e.snaps.map((s) => ({ name: s.name, image: url(s.image), state: s.state })), stills: e.stills.map(url) }
        }),
      })),
    }]
  })
}

export function serve(root, port = 0) {
  const base = realpathSync(root)
  const server = http.createServer((req, res) => {
    // Only this Mac, and only by its own name: a page from elsewhere must not read webcam pictures.
    if (!/^(127\.0\.0\.1|localhost)(:\d+)?$/.test(req.headers.host ?? '')) { res.writeHead(403).end(); return }
    const send = (type, body) => res.writeHead(200, { 'Content-Type': type, 'Cache-Control': 'no-store', 'X-Content-Type-Options': 'nosniff' }).end(body)
    const url = new URL(req.url, 'http://localhost')
    try {
      if (url.pathname === '/') return send('text/html; charset=utf-8', PAGE)
      if (url.pathname === '/data') return send('application/json', JSON.stringify(collect(base)))
      const file = realpathSync(path.join(base, decodeURIComponent(url.pathname.replace(/^\/f\//, ''))))
      if (!file.startsWith(base + path.sep) || !/\.(png|jpg)$/.test(file)) throw new Error('not served')
      res.writeHead(200, { 'Content-Type': file.endsWith('.png') ? 'image/png' : 'image/jpeg', 'Cache-Control': 'max-age=3600' })
      createReadStream(file).pipe(res)
    } catch { res.writeHead(404).end('Not found') }
  })
  return new Promise((ok, fail) => server.once('error', fail).listen(port, '127.0.0.1', () => ok({ server, url: `http://127.0.0.1:${server.address().port}` })))
}

const PAGE = `<!doctype html><html lang="en"><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1">
<title>Simulator camera tests</title><style>
:root{color-scheme:dark}
body{margin:0;padding:24px;background:#141416;color:#eee;font:15px/1.5 system-ui}
h1{font-size:20px;margin:0}h2{font-size:17px;margin:32px 0 0}h3{font-size:15px;margin:24px 0 8px}
p{margin:4px 0;color:#b4b4b8}.pass{color:#6fd08c}.fail{color:#ff8a80}.wait{color:#e8c16a}
.row{display:flex;gap:20px;overflow-x:auto;padding-bottom:12px;align-items:flex-start}
.snap{flex:none;display:flex;gap:10px}figure{margin:0;width:230px}
img{width:100%;border-radius:10px;border:1px solid #333;display:block}
figcaption{padding:6px 2px;font-weight:600;overflow-wrap:anywhere}
dl{margin:0;display:grid;grid-template-columns:auto 1fr;gap:0 10px;font-size:13px}dt{color:#9a9aa0}dd{margin:0;overflow-wrap:anywhere}
.changed{color:#ffd479;font-weight:600}pre{white-space:pre-wrap;color:#ff8a80;font-size:13px;margin:4px 0}
label{color:#b4b4b8}</style>
<h1>Simulator camera tests</h1><p id="s" role="status">Waiting for the first result</p>
<label><input type="checkbox" id="diff"> Only show pictures whose state changed between runs</label><main id="m"></main>
<script>
const el=(t,p={},...k)=>{const e=Object.assign(document.createElement(t),p);e.append(...k);return e}
const cls=s=>s==='passed'?'pass':s==='failed'||s==='not run'?'fail':'wait'
const sec=v=>v>=0.4?v.toFixed(2).replace(/\\.?0+$/,'')+' s':'1/'+Math.round(1/v)+' s'
const KEYS=[['Recipe',s=>s['app.recipeTitle']??'none'],['Look',s=>s['app.look']?s['app.look']+' '+s['app.lookIntensity']:'none'],
['Exposure',s=>s['device.exposureMode']],['Shutter',s=>s['device.shutter']&&sec(s['device.shutter'])],['ISO',s=>Math.round(s['device.iso'])],
['EV bias',s=>s['device.ev']],['Brightness',s=>{const v=s['device.stops'];return v==null?'':Math.abs(v)<.1?'correct':(v>0?'+':'')+v.toFixed(1)+' stops'}],
['White bal.',s=>s['device.whiteBalance']+' '+s['device.kelvin']+'K'],['Lens',s=>String(s['device.lens']).replace('AVCaptureDeviceTypeBuiltIn','').replace('Camera','')+' '+s['device.zoom']+'×'],
['Light',s=>s['scene.name']],['Notes',s=>[...(s['app.clamps']??[]),...(s['app.notes']??[])].join(' · ')]]
function draw(data){m.textContent='';let total=0
for(const o of data){m.append(el('h2',{textContent:o.name}),el('p',{textContent:o.source+' camera · '+o.status}))
const ids=[...new Set(o.runs.flatMap(r=>r.tests.map(t=>t.id)))]
for(const id of ids){const ts=o.runs.map(r=>[r,r.tests.find(t=>t.id===id)]);const h=el('h3',{textContent:id+' '})
for(const [r,t] of ts)h.append(el('span',{className:cls(t?.status),textContent:' '+(o.runs.length>1?r.label+': ':'')+(t?.status??'missing')+(t?.seconds?' in '+Math.round(t.seconds)+' s':'')}))
const row=el('div',{className:'row',tabIndex:0});row.setAttribute('aria-label',id+' pictures')
for(const name of [...new Set(ts.flatMap(([,t])=>t?.snaps.map(s=>s.name)??[]))]){const pair=el('div',{className:'snap'});let first=null,moved=false
for(const [r,t] of ts){const s=t?.snaps.find(s=>s.name===name);if(!s)continue;total++
const dl=el('dl');if(s.state)for(const [k,f] of KEYS){const v=String(f(s.state)??'');if(!v)continue;const c=first&&String(f(first)??'')!==v;moved||=c
dl.append(el('dt',{textContent:k}),el('dd',{textContent:v,className:c?'changed':''}))}
first??=s.state
pair.append(el('figure',{},el('a',{href:s.image},el('img',{src:s.image,alt:name+', '+r.label,loading:'lazy'})),el('figcaption',{textContent:name+(o.runs.length>1?' ('+r.label+')':'')}),dl))}
if(!diff.checked||moved)row.append(pair)}
for(const [r,t] of ts)for(const u of t?.stills??[]){total++;row.append(el('figure',{},el('a',{href:u},el('img',{src:u,alt:'Photo, '+r.label,loading:'lazy'})),el('figcaption',{textContent:'photo'+(o.runs.length>1?' ('+r.label+')':'')})))}
m.append(h);for(const [r,t] of ts)if(t?.messages?.length)m.append(el('pre',{textContent:r.label+': '+t.messages.join('\\n')}));m.append(row)}}
s.textContent=total+' pictures. This page updates by itself.'}
let last='';async function tick(){try{const t=await(await fetch('/data')).text();if(t!==last){last=t;const y=scrollY;draw(JSON.parse(t));scrollTo(0,y)}}catch{s.textContent='The gallery has stopped.'}}
diff.onchange=()=>draw(JSON.parse(last||'[]'));tick();setInterval(tick,2000)
</script></html>`

if (process.argv[1] && path.resolve(process.argv[1]) === fileURLToPath(import.meta.url)) {
  const [root, port] = process.argv.slice(2)
  if (!root || !existsSync(root)) { console.error('usage: gallery.mjs <output folder> [port]'); process.exit(64) }
  console.log(`Gallery: ${(await serve(root, Number(port ?? 0))).url}  (Ctrl-C to stop)`)
}
