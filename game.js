const $=id=>document.getElementById(id), cv=$('c'), g=cv.getContext('2d');
const SIGNS=['Follow me','I saw something','Stay away','I am safe','Suspicious here','Meet in the Atrium'];
const COLORS=['#ffc857','#5bc0eb','#f2668b','#9bdc7a'];
const PHASE=['Lobby','Round 1','Meeting','Vote','Round 2','Final meeting','Final vote','Match over'];
const keys={}, drawn={};
let token=localStorage.m4token, S=null, me={x:200,y:200,warp:-1}, warp=-1, panelKey='', dark=0, lastSync=0, actx;
$('name').value=localStorage.m4name||''; $('vol').value=localStorage.m4vol??.4;
$('vol').oninput=e=>localStorage.m4vol=e.target.value;

function beep(f=440){const v=+$('vol').value; if(!v)return; actx??=new AudioContext();
  const o=actx.createOscillator(), a=actx.createGain(); o.type='square'; o.frequency.value=f;
  a.gain.setValueAtTime(v*.08,actx.currentTime); a.gain.exponentialRampToValueAtTime(.001,actx.currentTime+.18);
  o.connect(a).connect(actx.destination); o.start(); o.stop(actx.currentTime+.2);}
let toastT; function toast(t){$('toast').textContent=t; clearTimeout(toastT); toastT=setTimeout(()=>$('toast').textContent='',3500);}
async function rpc(fn,body){
  const r=await fetch(CONFIG.url+'/rest/v1/rpc/'+fn,{method:'POST',headers:{apikey:CONFIG.key,'Content-Type':'application/json'},body:JSON.stringify(body)});
  const t=await r.text(), d=t?JSON.parse(t):null;
  if(!r.ok) throw Error(d?.message||'Server error '+r.status);
  return d;}
async function enter(code){
  if(CONFIG.url.includes('YOUR-')) return toast('Add your Supabase URL and key to config.js first.');
  try{const d=await rpc('join_room',{p_name:$('name').value,p_code:code});
    token=localStorage.m4token=d.token; localStorage.m4name=$('name').value; warp=-1; beep(660);}
  catch(e){toast(e.message)}}
$('create').onclick=()=>enter(null);
$('join').onclick=()=>$('code').value.trim()?enter($('code').value):toast('Enter a room code.');
function leave(){token=null; delete localStorage.m4token; S=null; panelKey=''; $('menu').hidden=false; $('panel').hidden=$('hud').hidden=$('bar').hidden=true;}

async function act(p_do,p_target=null,p_n=0){
  try{await rpc('act',{p_token:token,p_do,p_target,p_n}); beep(520);
    if(p_do==='ability') toast(S.me.role==='medic'?'Your save is placed.':'Your mark is placed.');}
  catch(e){toast(e.message)}}
const nearest=()=>S.players.filter(p=>p.id!==S.me.id&&p.alive)
  .sort((a,b)=>Math.hypot(a.x-me.x,a.y-me.y)-Math.hypot(b.x-me.x,b.y-me.y))[0]?.id??null;
const playing=()=>S&&(S.phase===1||S.phase===4);

async function loop(){
  if(token) try{
    const sent=token, d=await rpc('sync',{p_token:token,p_x:me.x,p_y:me.y,p_warp:warp});
    if(sent===token) apply(d);
  }catch(e){ if(e.message==='Session expired') leave(); toast(S?'Reconnecting… '+e.message:e.message); }
  setTimeout(loop,180);}

function apply(d){
  const old=S; S=d; lastSync=performance.now();
  // Take the server position after a spawn or swap, when frozen, or if far out of step.
  if(d.me.warp!==warp||!playing()||Math.hypot(d.me.x-me.x,d.me.y-me.y)>120){me.x=d.me.x; me.y=d.me.y; warp=d.me.warp;}
  if(old&&old.phase!==d.phase){beep(d.phase===7?880:300); if(d.phase===2||d.phase===5) dark=1;}
  if(old) for(const p of d.players) if(!old.players.some(o=>o.id===p.id)) toast(p.name+' joined.');
  if(old) for(const p of old.players) if(!d.players.some(o=>o.id===p.id)) toast(p.name+' left.');
  $('menu').hidden=true; hud(); panel();}

function hud(){
  const m=S.me, left=Math.ceil(S.left||0), on=playing();
  $('hud').hidden=$('bar').hidden=S.phase===0;
  $('hud').textContent=`${PHASE[S.phase]}  ${left/60|0}:${String(left%60).padStart(2,'0')}   ${roomName(me.x,me.y)}\nYou are ${m.role==='medic'?'the Medic':m.role==='spark'?'the Spark':'a Civilian'}${m.alive?'':' (spectating)'}. Signs ${m.signs}. Arrow ${m.arrow?'used':'ready'}.${m.note?' '+m.note:''}`;
  const key=[S.phase,m.role,m.alive,m.used,m.swapped,m.arrow,m.signs].join();
  if($('bar').dataset.k===key)return; $('bar').dataset.k=key; $('bar').replaceChildren();
  if(!on||!m.alive)return;
  if(m.role!=='civilian') add($('bar'),'button',(m.role==='medic'?'Save':'Mark')+' (E)',()=>act('ability',nearest())).disabled=m.used;
  if(m.role==='spark') add($('bar'),'button','Swap (Q)',()=>act('swap')).disabled=m.swapped;
  add($('bar'),'button','Arrow (F)',()=>act('arrow',nearest())).disabled=m.arrow;
  SIGNS.forEach((s,i)=>add($('bar'),'button',`${i+1} ${s}`,()=>act('sign',null,i)).disabled=!m.signs);}

function add(parent,tag,text,fn){const e=document.createElement(tag); e.textContent=text; if(fn)e.onclick=fn; parent.append(e); return e;}
function panel(){
  const p=$('panel'), host=S.host===S.me.id, ph=S.phase;
  p.hidden=playing(); if(p.hidden){panelKey='';return;}
  const key=JSON.stringify([ph,S.host,S.me.vote,S.msg,S.players.map(q=>[q.id,q.ready,q.alive,q.online,q.role])]);
  if(key===panelKey)return; panelKey=key; p.replaceChildren();
  add(p,'h2',ph===0?'Room '+S.code:ph===7?S.winner:PHASE[ph]);
  if(S.msg) add(p,'p',S.msg);
  if(ph===2||ph===5) add(p,'p','Talk it through. Voting opens when the timer ends.');
  S.players.forEach((q,i)=>{
    const status=ph===0?(q.ready?'ready':'not ready')+(q.id===S.host?', host':''):ph===7?q.role:q.alive?'active':'out';
    const can=(ph===3||ph===6)&&S.me.alive&&!S.me.vote&&q.alive&&q.id!==S.me.id;
    const b=add(p,'button',`${q.name}${q.id===S.me.id?' (you)':''}: ${status}${q.online?'':', offline'}${S.me.vote===q.id?', your vote':''}`,can?()=>act('vote',q.id):null);
    b.disabled=!can; b.style.color=COLORS[i];});
  if(ph===0){
    for(let i=S.players.length;i<4;i++) add(p,'button','Waiting for a player').disabled=true;
    add(p,'button','Copy room code',()=>navigator.clipboard.writeText(S.code).then(()=>toast('Copied.')));
    add(p,'button',S.me.ready?'Not ready':'Ready up',()=>act('ready'));
    if(host) add(p,'button','Start match',()=>act('start')).disabled=S.players.length<4||!S.players.every(q=>q.ready);
    add(p,'button','Leave room',leave);}
  if(ph===7){ if(host) add(p,'button','Play again',()=>act('lobby')); else add(p,'p','Waiting for the host to start a rematch.'); add(p,'button','Leave room',leave);}}

addEventListener('keydown',e=>{
  if(e.target.tagName==='INPUT')return; const k=e.key.toLowerCase(); keys[k]=1;
  if(k.startsWith('arrow'))e.preventDefault();
  if(e.repeat||!playing()||!S.me.alive)return;
  if(k==='e'&&S.me.role!=='civilian')act('ability',nearest());
  if(k==='q'&&S.me.role==='spark')act('swap');
  if(k==='f')act('arrow',nearest());
  if(k>='1'&&k<='6')act('sign',null,k-1);});
addEventListener('keyup',e=>keys[e.key.toLowerCase()]=0);
addEventListener('blur',()=>{for(const k in keys)keys[k]=0});

let last=performance.now(), step=0;
function frame(now){
  const dt=Math.min(.05,(now-last)/1000); last=now;
  const W=cv.width=innerWidth, H=cv.height=innerHeight;
  if(S&&S.phase){
    if(playing()&&now-lastSync<2000){
      let dx=!!(keys.d||keys.arrowright)-!!(keys.a||keys.arrowleft), dy=!!(keys.s||keys.arrowdown)-!!(keys.w||keys.arrowup);
      const v=160*dt/(Math.hypot(dx,dy)||1);
      if(dx&&walkable(me.x+dx*v,me.y))me.x+=dx*v;
      if(dy&&walkable(me.x,me.y+dy*v))me.y+=dy*v;
      if((dx||dy)&&(step+=dt)>.3){step=0;beep(90);}}
    const z=Math.max(1.3,Math.min(W,H)/420);
    g.save(); g.translate(W/2,H/2); g.scale(z,z); g.translate(-me.x,-me.y);
    FLOOR.forEach(f=>{g.fillStyle='#4a425c';g.fillRect(...f)});
    ROOMS.forEach(([n,floor,c,obs],i)=>{const x=i%5*400,y=(i/5|0)*400;
      g.fillStyle=floor;g.fillRect(x+30,y+30,340,340);
      g.fillStyle=c;g.globalAlpha=.15;
      for(let a=50;a<350;a+=40)for(let b=50;b<350;b+=40)if((a*7+b*3+i*11)%9<3)g.fillRect(x+a,y+b,i%2?14:4,4);
      g.globalAlpha=i?1:.7+.3*Math.sin(now/400);
      obs.forEach(o=>g.fillRect(x+o[0],y+o[1],o[2],o[3]));
      g.globalAlpha=1;g.font='18px "Pixelify Sans"';g.textAlign='center';g.fillText(n,x+200,y+55);});
    g.font='11px "Atkinson Hyperlegible"';
    S.signs.forEach(s=>{const w=g.measureText(SIGNS[s.msg]).width+8;g.fillStyle='#eee6d8';g.fillRect(s.x-w/2,s.y-30,w,15);g.fillRect(s.x-1,s.y-15,2,10);g.fillStyle='#141022';g.fillText(SIGNS[s.msg],s.x,s.y-19);});
    S.players.forEach((p,i)=>{
      const mine=p.id===S.me.id;
      if(!p.alive&&!mine)return;
      const q=drawn[p.id]??={x:p.x,y:p.y}, t=Math.hypot(p.x-q.x,p.y-q.y)>100?1:Math.min(1,dt*12);
      q.x+=(p.x-q.x)*t; q.y+=(p.y-q.y)*t;
      const {x,y}=mine?me:q;
      g.globalAlpha=p.alive?1:.4;
      g.fillStyle=COLORS[i];g.fillRect(x-8,y-6,16,14);g.fillRect(x-6,y-14,12,8);
      g.fillStyle='#141022';g.fillRect(x-4,y-11,3,3);g.fillRect(x+2,y-11,3,3);
      if(mine||p.shown){g.fillStyle='#fff';g.fillText(mine?'You':p.name,x,y-19);}
      g.globalAlpha=1;});
    g.restore();
    const light=g.createRadialGradient(W/2,H/2,90*z,W/2,H/2,240*z);
    light.addColorStop(0,'#0000'); light.addColorStop(1,'#07050ee6'); g.fillStyle=light; g.fillRect(0,0,W,H);
    if(dark>0){g.fillStyle=`rgba(0,0,0,${dark})`;g.fillRect(0,0,W,H);dark-=dt/2.5;}
  }
  requestAnimationFrame(frame);}
loop(); requestAnimationFrame(frame);
