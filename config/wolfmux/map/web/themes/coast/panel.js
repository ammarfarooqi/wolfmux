import { activity, lastWrite } from '../../scene/activity.js';
import { mergeEvents, ageText, timeSince, sortTasks } from '../../ui/model.mjs';

const paths={
  wolf:'M1 2 9 6 12 5 15 6 23 2 21 12 23 14 12 23 1 14 3 12ZM5 10 9 15 11 15 10 12ZM19 10 14 12 13 15 15 15ZM10 17 12 20 14 17Z',
  mail:'M3 5h18v14H3z M3 6l9 7 9-7', search:'M17 10a7 7 0 1 1-14 0 7 7 0 1 1 14 0 M15 15l6 6',
  alert:'M12 2 1 21h22L12 2ZM12 9v5M12 17v.3', close:'M6 6l12 12M18 6 6 18',
  history:'M3 6v6h6 M3 12a9 9 0 1 1 3 7M12 7v5l3 2', plus:'M5 12h14M12 5v14', minus:'M5 12h14',
  fit:'M3 8V3h5M16 3h5v5M21 16v5h-5M8 21H3v-5 M9 12a3 3 0 1 0 6 0 3 3 0 1 0-6 0',
  back:'M20 12H4m7-7-7 7 7 7', go:'m9 6 6 6-6 6', crown:'M3 6l5 5 4-7 4 7 5-5-2 11H5z M6 20h12',
};
function node(tag,cls,text) {
  const e=document.createElement(tag);
  if(cls)e.className='bay-'+cls;
  if(text!=null)e.textContent=text;
  return e;
}
const div=(cls,text)=>node('div',cls,text);
function icon(type) {
  const ns='http://www.w3.org/2000/svg', svg=document.createElementNS(ns,'svg'), path=document.createElementNS(ns,'path');
  svg.setAttribute('viewBox','0 0 24 24');
  svg.setAttribute('aria-hidden','true');
  path.setAttribute('d',paths[type]);
  path.setAttribute('fill-rule','evenodd');
  svg.append(path);
  return svg;
}
function button(cls,title,fn,...parts) {
  const b=node('button',cls);
  b.type='button';
  b.title=title;
  b.setAttribute('aria-label',title);
  b.append(...parts);
  b.addEventListener('click',fn);
  return b;
}
const count=(n,str)=>n+' '+str+(n===1?'':'s');
const value=v=>v??'not known';
const active=t=>t.agents.filter(a=>a.state==='running');
const statusName={approval:'Permission needed',blocked:'Blocked',review:'In review',working:'Working',stopped:'Stopped'};
const taskName={open:'Open',in_progress:'In progress',review:'In review',blocked:'Blocked',closed:'Closed'};
const urgentName={approval:'Permission needed',blocked:'Blocked',lead_down:'Lead down'};

export function createPanel(host,{onSelect,onFocusTeam,onFlyTo,onZoom}={}) {
  const ui=div('ui'), top=div('header'), controls=div('controls'), foot=div('footer'), zoom=div('footer');
  zoom.classList.add('bay-zoom','bay-card');
  ui.append(top,controls,foot,zoom);
  host.append(ui);
  let snapshot, teams=[], agents=new Map(), project=new Map(), events=[], selected, teamId, view, query='', recent, connection, overflow;
  let drawer, shown, showStopped=false;
  const at=()=>Date.parse(snapshot.at);
  const teamOf=id=>teams.find(t=>t.id===id || t.agents.some(a=>a.id===id));
  const who=id=>id==='human'?'You':agents.has(id)?teamOf(id).name+'.'+agents.get(id).role:'not known';
  const urgency=()=>snapshot.trouble.filter(i=>urgentName[i.kind]);
  const mail=()=>snapshot.trouble.filter(i=>i.kind==='human_mail');
  function go(target) {
    if(onFlyTo)onFlyTo(target);
    else if(target.agent)onSelect?.(target.agent);
    else onFocusTeam?.(target.team??null);
  }
  function home() {
    selected=teamId=view=null;
    onFocusTeam?.(null);
    render();
  }
  function flyAgent(id) {
    const t=teamOf(id);
    if(!t)return;
    selected=id;
    teamId=t.id;
    view='agent';
    if(agents.get(id)?.state!=='stopped')go({agent:id});
    render();
  }
  function flyTeam(id) {
    selected=null;teamId=id;view='team';
    if(teamOf(id)?.state!=='stopped')go({team:id});
    render();
  }
  function inspect(item) {
    if(item.agent && agents.has(item.agent))flyAgent(item.agent);
    else if(item.team)flyTeam(item.team);
  }
  function open(v) {
    view=view===v?selected?'agent':teamId?'team':null:v;
    render();
    if(view==='find')drawer.querySelector('input').focus();
  }
  function row(title,sub,fn,status='',state='') {
    const body=div('copy'), line=div('split');
    line.append(node('strong','clip',title),node('span','state',status));
    body.append(line);
    if(sub) {
      const note=div('sub',sub);
      note.classList.add('bay-clip');
      body.append(note);
    }
    const b=button('row',[title,status,sub].filter(Boolean).join(' · '),fn,body);
    b.dataset.activity=state;
    return b;
  }
  function roster(a) {
    const state=activity(a,snapshot.at),task=sortTasks(a.tasks)[0];
    const b=row(a.role,task?.title || (a.kind==='lead'?'Team lead':'No open task'),
      ()=>flyAgent(a.id),statusName[state]||lastWrite(a,snapshot.at),state);
    if(a.kind==='lead') {
      const mark=icon('crown');mark.classList.add('bay-warm');b.prepend(mark);
    }
    return b;
  }
  function section(title,text) {
    const block=div('section');
    block.append(div('kicker',title));
    if(text)block.append(div('task',text));
    return block;
  }
  function teamBody(t,list) {
    const bar=div('statbar');
    for(const [name,n] of [['Running',active(t).length],['In progress',t.counts?.in_progress],['Review',t.counts?.review],['Done today',t.counts?.done_today]]) {
      const stat=div();stat.append(node('b','',value(n)),name);bar.append(stat);
    }
    drawer.insertBefore(bar,list);
    if(t.state==='orphaned')list.append(section('Lead down','The team lead is stopped.'));
    for(const a of active(t))list.append(roster(a));
    const stopped=t.agents.filter(a=>a.state==='stopped');
    if(stopped.length) {
      list.append(row(count(stopped.length,'stopped agent'),'',()=>{showStopped=!showStopped;render();},showStopped?'Hide':'Show'));
      if(showStopped || t.state==='stopped')for(const a of stopped)list.append(roster(a));
    }
  }
  function agentBody(a,list) {
    const state=activity(a,snapshot.at),ctx=a.context_percent;
    const identity=section(a.kind==='lead'?'Team lead':'Worker',value(a.model));
    const last=ageText(timeSince(a.wrote_at,at()));
    identity.append(div('sub','Last write · '+last));
    const label=div('state',statusName[state]||lastWrite(a,snapshot.at));
    identity.dataset.activity=state;
    identity.prepend(label);
    label.style.float='right';
    list.append(identity);
    if(a.approval)list.append(section('Permission needed','Requested '+ageText(timeSince(a.approval.since,at()))));
    for(const task of sortTasks(a.tasks)) {
      const block=section((taskName[task.status]||task.status)+' · '+task.id,task.title);
      if(task.status==='blocked')block.firstChild.classList.add('bay-bad');
      block.append(div('sub',[task.class,ageText(timeSince(task.since,at()))].filter(Boolean).join(' · ')));
      list.append(block);
    }
    if(!a.tasks.length)list.append(section('Tasks','No open task'));
    const usage=section('Context used'),meter=div('meter'),fill=div(ctx>=85?'bad':'good');
    fill.style.width=(Math.max(0,Math.min(100,ctx??0)))+'%';
    usage.firstChild.classList.add('bay-split');
    usage.firstChild.append(node('span',ctx>=85?'bad':'good',ctx==null?'not known':ctx+'%'));
    meter.append(fill);usage.append(meter);
    const cpu=a.cpu_percent==null?'not known':a.cpu_percent+'%', ram=a.rss_kb==null?'not known':Math.round(a.rss_kb/1024)+' MB';
    usage.append(div('sub','CPU '+cpu+'    ·    Memory '+ram));
    list.append(usage);
  }
  function directory(list) {
    list.replaceChildren();
    const q=query.toLowerCase().trim();
    for(const t of teams) {
      const roles=t.agents.filter(a=>a.role.toLowerCase().includes(q));
      if(!roles.length && !(project.get(t.id)+' '+t.name).toLowerCase().includes(q))continue;
      list.append(row(t.name,project.get(t.id),()=>flyTeam(t.id),t.state==='stopped'?'Parked':active(t).length+' running'));
      if(q)for(const a of roles)list.append(roster(a));
    }
    if(!list.childElementCount)list.append(section('No matching teams or agents'));
  }
  function route(e) {
    if(e.kind==='task_status')return who(e.to)+' · '+(taskName[e.status]||value(e.status));
    return who(e.from)+' → '+who(e.to);
  }
  function showEvent(e) {
    recent=e;
    const id=e.to || e.from;
    if(id==='human')go({human:true});
    else if(agents.has(id))flyAgent(id);
    render();
  }
  function displayDrawer() {
    const t=teamOf(teamId),a=agents.get(selected);
    const info={team:[project.get(teamId),t?.name],agent:[t?.name,a?.role],find:['Teams & agents','Directory'],urgent:['Needs you','Attention'],mail:['You','Unread mail'],history:['This session','Activity']}[view];
    const prior=shown===view ? drawer?.querySelector('.bay-scroll')?.scrollTop : 0;
    const focused=drawer?.querySelector('input')===document.activeElement;
    drawer?.remove();shown=view;
    if(!info || !info[1])return;
    drawer=div('drawer');
    drawer.classList.add('bay-card');
    const title=div('heading'), text=div(),list=div('scroll');
    text.append(div('kicker',info[0]),node('h2','',info[1]));
    title.append(text,button('',view==='agent'?'Back to team':'Close',()=>view==='agent'?flyTeam(teamId):view==='team'?home():open(view),icon(view==='agent'?'back':'close')));
    drawer.append(title,list);
    if(view==='team')teamBody(t,list);
    if(view==='agent')agentBody(a,list);
    if(view==='find') {
      const f=node('input','find'); f.type='search';f.placeholder='Find a project, team or agent';f.value=query;
      f.setAttribute('aria-label',f.placeholder);
      f.addEventListener('input',()=>{query=f.value;directory(list);});
      drawer.insertBefore(f,list);
      directory(list);
    }
    if(view==='urgent')for(const item of urgency())list.append(row(urgentName[item.kind],item.text,()=>inspect(item),teamOf(item.team)?.name));
    if(view==='mail') {
      for(const item of mail())list.append(row(value(item.count)+' unread',item.text,()=>go({human:true}),'Find You'));
      list.append(section('Recent subjects'));
    }
    if(view==='history' && overflow)list.append(section('More activity',String(overflow)));
    if(view==='mail'||view==='history') {
      const items=events.filter(e=>view!=='mail'||(e.kind==='message' && e.to==='human'));
      if(!items.length)list.append(div('section','No events received this session.'));
      for(const e of items)list.append(row(route(e),e.subject,()=>showEvent(e)));
    }
    ui.append(drawer);list.scrollTop=prior||0;
    if(focused)drawer.querySelector('input')?.focus();
  }
  function render() {
    if(!snapshot)return;
    const running=teams.filter(t=>t.state!=='stopped'),summary=div();
    const caption=connection==='lost'?'Disconnected':count(running.length,'team')+' · '+running.reduce((n,t)=>n+active(t).length,0)+' running';
    summary.append(node('strong','','Wolfmux'),node('span','',caption));
    const brand=button('brand','Whole machine',home,icon('wolf'),summary);
    brand.classList.add('bay-card');
    top.replaceChildren(brand);
    const n=urgency().length, unread=mail().reduce((v,i)=>v+(i.count??0),0);
    controls.replaceChildren(button('card','Find teams and agents',()=>open('find'),icon('search')));
    if(n) {
      const jump=button('card',n+' need attention',()=>n===1?inspect(urgency()[0]):open('urgent'),icon('alert'),node('span','word','Needs you'),node('span','pill',n));
      jump.classList.add('bay-urgent');controls.append(jump);
    }
    controls.append(button('card',unread+' unread messages',()=>open('mail'),icon('mail'),node('span','pill',unread)));
    foot.replaceChildren(button('card','Activity',()=>open('history'),icon('history'),'Activity'));
    if(recent) {
      const b=button('recent','Inspect event',()=>showEvent(recent),node('strong','clip',route(recent)),div('clip',value(recent.subject)));
      b.classList.add('bay-card');
      foot.append(b);
    }
    displayDrawer();
  }
  zoom.append(button('','Zoom out',()=>onZoom?.(-1),icon('minus')),button('','Whole machine',home,icon('fit')),button('','Zoom in',()=>onZoom?.(1),icon('plus')));
  return {
    setSnapshot(s){
      snapshot=s;
      teams=s.projects.flatMap(p=>p.teams);
      agents=new Map(teams.flatMap(t=>t.agents.map(a=>[a.id,a])));
      project=new Map(s.projects.flatMap(p=>p.teams.map(t=>[t.id,p.id])));
      render();
    },
    addEvents(list){events=mergeEvents(events,list);if(list.length)recent=events[0];render();},
    select(id){selected=id;if(id)teamId=teamOf(id)?.id;view=id?'agent':teamId?'team':null;render();},
    selectTeam(id){teamId=id;selected=null;view=id?'team':null;showStopped=false;render();},
    setConnection(state){if(connection!==state){connection=state;render();}},
    setOverflow(n){overflow=n;render();},
    inspectEvent(e){if(e)showEvent(e);},
    dispose(){ui.remove();},
  };
}
