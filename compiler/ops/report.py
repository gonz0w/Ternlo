"""Self-contained local report. Only aggregate benchmark results are embedded."""
import json
from pathlib import Path

root=Path(__file__).resolve().parents[1]/"_build/m12"
data={name:json.loads((root/(name+".json")).read_text())
      for name in ["blue-load","green-load","paired","compiler"]}
html="""<!doctype html>
<html lang="en"><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1">
<title>Ternlo · M12 performance</title>
<style>
body{background:#f4f6f5;color:#173035;font:16px/1.55 system-ui;margin:0}
main{margin:36px auto;padding:0 22px;max-width:920px}h1,h2{letter-spacing:-.04em;line-height:1.2}
h1{font-size:clamp(31px,5vw,49px);margin:10px 0}small,header{color:#395c5f}header{font-weight:700;letter-spacing:.1em}
section{background:white;border:1px solid #d6dfdc;border-radius:14px;margin:20px 0;padding:22px;overflow:auto}
h2{margin:0 0 15px}select{padding:8px;color:#114e54;background:white;border:1px solid #7e9d9d;border-radius:6px}
table{width:100%;border-collapse:collapse;font-variant-numeric:tabular-nums}
td,th{padding:9px;text-align:right;white-space:nowrap;border-bottom:1px solid #edf0ee}td:first-child,th:first-child{text-align:left}
#bars{display:flex;align-items:end;gap:4px;height:178px;border-bottom:1px solid #657979;margin-top:23px}
.bar{flex:1;background:#127b70;border-radius:4px 4px 0 0;text-align:center;position:relative}
.bar:hover{background:#064c45}.bar span{position:absolute;top:-21px;font-size:12px;left:0;width:100%}
#summary{font-size:23px;font-weight:650;color:#12594d}summary{cursor:pointer}pre{font-size:13px}
@media(max-width:660px){.bar span{writing-mode:vertical-rl;top:6px;color:white;left:18%}td,th{padding:6px}}
</style><main><header>TERNLO &nbsp; / &nbsp; M12 &nbsp; / &nbsp; LOCAL RUN</header>
<h1>Multi-sensor service</h1>
<p>OTP 29 · PostgreSQL 18.6 · macOS ARM64 · 8 concurrent clients · 16 TLS workers · 8 database connections</p>
<section><h2>Mixed load through the local gateway</h2>
<label>Release <select id="release"><option value="green-load">1.1.0 · 120 s</option><option value="blue-load">1.0.0 · 60 s</option></select></label>
<p id="summary"></p>
<div id="bars"></div><small>Requests per second in consecutive 10-second windows. Bar scale starts at zero.</small>
<div id="latency"></div><p id="db"></p>
<small>Four latest reads per write, fresh TLS connection for every request. Percentiles cover successful requests including connection setup. Database size and test duration differed. These rates measure this load generator and service together.</small></section>
<section><h2>Latest reading · equal request rate</h2>
<div id="pair"></div><p>Eight alternating six-second windows at 200 reads/s, directly to each release on the same data. Values are medians of four windows per release. Query time includes pool checkout and decoding.</p>
<details><summary>Individual windows</summary><div id="runs"></div></details></section>
<section><h2>Compiler · eight modules</h2><div id="build"></div>
<p>Median of three runs per mode. Includes front-end checks, lowering, code generation and artifact assembly. Excludes CLI startup and output writes. All builds produced the same artifact bytes.</p></section>
<details><summary>Aggregate input data</summary><pre id="raw"></pre></details></main>
<script>
const d=DATA, el=id=>document.getElementById(id), fmt=n=>n.toLocaleString('en-US');
function table(dest,head,rows){
 const t=document.createElement('table');
 for(const row of [head,...rows]){
   const tr=t.insertRow();
   for(const v of row){const cell=document.createElement(row===head?'th':'td');cell.textContent=v;tr.append(cell)}
 }
 el(dest).replaceChildren(t)
}
function draw(){
 const a=d[el('release').value];
 el('summary').textContent=fmt(a.requests)+' requests · '+fmt(a.successful_per_second)+' successful/s · '+a.failures+' failures';
 el('bars').replaceChildren();
 for(const n of a.requests_per_10s){
   const b=document.createElement('div');b.className='bar';b.style.height=(n/320)+'%';
   const s=document.createElement('span');s.textContent=Math.round(n/10);b.append(s);el('bars').append(b);
 }
 table('latency',['Latency, ms','Count','p50','p95','p99','Max'],['successful_ms','read_ms','write_ms'].map((key,i)=>{
  const x=a[key];return [['All','GET','PUT'][i],fmt(x.n),x.p50,x.p95,x.p99,x.p100]}));
 el('db').textContent=fmt(a.committed_readings_events[0])+' new readings and '+fmt(a.committed_readings_events[1])+' matching events committed.'
}
el('release').onchange=draw;draw();
const names={blue:'1.0.0 · LIMIT 50',green:'1.1.0 · LIMIT 1'};
const cols=['Release','Reads/s','p95, ms','Mean query, µs'];
const values=(k,v)=>[names[k],v.rps,v.p95_ms.toFixed(3),v.query_us.toFixed(2)];
table('pair',cols,Object.entries(d.paired.medians).map(([k,v])=>values(k,v)));
table('runs',cols,d.paired.runs.map(v=>values(v.slot,v)));
table('build',['Mode','Median, ms','Hits','Misses'],['serial','parallel','warm'].map(k=>{const v=d.compiler[k];return [k,v.median_ms,v.hits,v.misses]}));
el('raw').textContent=JSON.stringify(d,null,2);
</script></html>"""
(root/"report.html").write_text(html.replace("const d=DATA", "const d="+json.dumps(data).replace("<",r"\u003c")))
