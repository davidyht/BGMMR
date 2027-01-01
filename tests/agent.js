// Runs the real agent file against made-up game objects, with a fake Mono runtime. Use: node tests/agent.js
const fs=require('fs'),vm=require('vm'); const src=fs.readFileSync(__dirname+'/../helper/bgmmr-agent.js','utf8');
function run(o){
  const objs=[null]; const P=v=>({v,isNull:()=>v===null||v===undefined,readCString:()=>v,readPointer(){return v.cell},readS32(){return v.cell},add(n){if(typeof v==='string')return n===16?{readS32:()=>v.length}:P(v);if(v.ints)return n===24?P({cell:v.ints.length/4}):{readByteArray:b=>new Int32Array(v.ints.slice(0,b/4)).buffer};return P(n===24?{cell:v.len===undefined?v.length:v.len}:{arr:v,i:(n-32)/8,get cell(){const x=this.arr[this.i];return P(x===undefined?null:x)}})},readU32(){return v.cell},readUtf16String:()=>v});
  const NULL=P(null); const classes=o.classes; const sent=[]; let timer;
  const fns={mono_get_root_domain:()=>P('d'),mono_thread_attach:()=>P(1),mono_assembly_foreach:(cb)=>{cb(P('Assembly-CSharp'));cb(P('Blizzard.T5.ServiceLocator'))},mono_assembly_get_image:a=>a,mono_image_get_name:a=>a,
   mono_class_from_name:(i,n,c)=>classes[c.v]?P({k:c.v}):NULL, mono_class_get_field_from_name:(k,f)=>{const c=classes[k.v.k]||{f:[]};return c.f.includes(f.v)?P(f.v):NULL},
   mono_class_vtable:(d,k)=>k, mono_field_static_get_value:(vt,f,out)=>{if(o.fail&&o.fail())throw new Error('boom');out.v.cell=P(classes[vt.v.k].inst||null)},
   mono_field_get_value:(ob,f,out)=>{const x=ob.v.o[f.v];out.v.cell=typeof x==='number'?x:P(x===undefined?null:x)}, mono_object_get_class:ob=>P({k:typeof ob.v==='string'?'String':ob.v.k}), mono_class_get_name:k=>P(k.v.k), mono_string_chars:s=>s};
  const ctx={NULL,Process:{pointerSize:8,getModuleByName:()=>({findExportByName:n=>P(n)})},Module:{},Memory:{allocUtf8String:s=>P(s),alloc:()=>P({cell:null})},
   NativeFunction:function(p){return fns[p.v]},NativeCallback:function(f){return f},send:m=>sent.push(JSON.parse(JSON.stringify(m))),setInterval:f=>{timer=f},Error,Int32Array};
  vm.runInNewContext(src,ctx); for(let i=1;i<(o.ticks||1);i++)timer(); return sent;}
const ob=(k,o)=>({k,o}); const list=a=>ob('List',{_items:a,_size:a.length});
// a player is a name, or [name, card id, health, damage, armor]
const tags=o=>{const a=[];for(const k in o)a.push(+k,-1,+k,o[k]);a.push(-1,0,45,0);return ob('TagMap',{m_values:ob('Dictionary',{_entries:{ints:a.concat(0,0,0,0)},_count:a.length/4})})};
function world(names,mode='Solo'){const card=n=>{const [name,id,hp,dmg,arm]=[].concat(n);return ob('PlayerLeaderboardCard',{m_playerHeroEntity:id===undefined?null:ob('Entity',{m_cardIdInternal:id,m_tags:tags({49:1,...(hp===undefined?{}:{45:hp}),...(dmg?{44:dmg}:{}),...(arm?{292:arm}:{})})}),m_overlay:ob('PlayerLeaderboardPlayerOverlay',{m_heroActor:ob('PlayerLeaderboardMainCardActor',{m_playerNameText:ob('UberText',{m_Text:name})})})})};
 return {Entity:{f:['m_cardIdInternal','m_tags']},TagMap:{f:['m_values']},Dictionary:{f:['_entries','_count']},List:{f:['_items','_size']},String:{f:[]},UberText:{f:['m_Text']},
 PlayerLeaderboardManager:{f:['s_instance','m_teams'],inst:names&&ob('PlayerLeaderboardManager',{m_teams:list(names.map(n=>ob('PlayerLeaderboard'+mode+'Team',{m_playerLeaderboardCards:list((mode==='Duos'&&Array.isArray(n[0])?n:[n]).map(card))})))})},
 PlayerLeaderboardTeam:{f:['m_playerLeaderboardCards']},PlayerLeaderboardSoloTeam:{f:['m_playerLeaderboardCards']},PlayerLeaderboardDuosTeam:{f:['m_playerLeaderboardCards']},PlayerLeaderboardCard:{f:['m_overlay','m_playerHeroEntity']},PlayerLeaderboardPlayerOverlay:{f:['m_heroActor']},PlayerLeaderboardMainCardActor:{f:['m_playerNameText']},
 BnetPresenceMgr:{f:['s_instance','m_myPlayer'],inst:ob('BnetPresenceMgr',{m_myPlayer:ob('BnetPlayer',{m_account:ob('BnetAccount',{m_battleTag:ob('BnetBattleTag',{m_name:'Me'})})})})},BnetPlayer:{f:['m_account']},BnetAccount:{f:['m_battleTag']},BnetBattleTag:{f:['m_name']}};}
const nm=x=>x.players.map(p=>p.name).join(); let ok=0,bad=0; const t=(n,c,x)=>{c?ok++:bad++; console.log(c?'ok  ':'FAIL',n,c?'':JSON.stringify(x))}; let r,w;
r=run({classes:world(['A','Me','韩'])}); t('solo names and own name',r[0].payload===undefined&&nm(r[0])==='A,Me,韩'&&r[0].mode==='solo'&&r[0].me==='Me'&&!('problem' in r[0]),r);
r=run({classes:world(['A','B'],'Duos')}); t('duos',r[0].mode==='duos',r);
r=run({classes:world(null)}); t('menu: empty, no problem',r[0].players.length===0&&!r[0].problem,r);
w=world(null); w.PlayerLeaderboardCard.f=[]; r=run({classes:w}); t('renamed field is reported in the menu',/m_overlay/.test(r[0].problem),r);
w=world(null); delete w.PlayerLeaderboardManager; r=run({classes:w}); t('removed class is reported',/PlayerLeaderboardManager/.test(r[0].problem),r);
w=world(['A']); w.PlayerLeaderboardMainCardActor.f=[]; r=run({classes:w}); t('in a match with unreadable names: reported',!!r[0].problem&&!r[0].players.length,r);
w=world(['A']); delete w.BnetPresenceMgr; r=run({classes:w}); t('no own name: list still works',nm(r[0])==='A'&&r[0].me===null&&!r[0].problem,r);
let n=0; r=run({classes:world(['A']),ticks:4,fail:()=>true}); t('4 failed reads: no problem yet',r.every(x=>x.type==='error'),r);
r=run({classes:world(['A']),ticks:6,fail:()=>true}); t('5 failed reads: problem',r.some(x=>x.problem),r);
let c=0; r=run({classes:world(['A']),ticks:8,fail:()=>++c<=5}); t('recovers after failures',nm(r[r.length-1])==='A'&&!r[r.length-1].problem,r);

function cache(w,type,vals){ // services in a Dictionary, NetCache in Blizzard's Map
 const dict=vs=>{const a=[];vs.forEach(v=>a.push(0,ob('Type',{}),v));for(let i=0;i<9;i++)a.push(0,null,null);a.len=vs.length+3;return ob('Dictionary',{_entries:a,_count:vs.length})};
 const map=vs=>{const a=[...vs,null,null,null];return ob('Map',{valueSlots:a,touchedSlots:vs.length+1})};
 Object.assign(w,{Dictionary:{f:['_entries','_count']},Map:{f:['valueSlots','touchedSlots']},Type:{f:[]},Other:{f:[]},ServiceInfo:{f:['<Service>k__BackingField']},ServiceLocator:{f:['m_services']},NetCache:{f:['m_netCache']},
 NetCacheBaconRatingInfo:{f:['<Rating>k__BackingField','<DuosRating>k__BackingField']},
 ServiceManager:{f:['s_runtimeServices'],inst:ob('ServiceLocator',{m_services:type==='dict'?dict([ob('ServiceInfo',{'<Service>k__BackingField':ob('Other',{})}),null,ob('ServiceInfo',{}),ob('ServiceInfo',{'<Service>k__BackingField':ob('NetCache',{m_netCache:map(vals)})})]):null})}}); return w;}
const info=(s,d)=>ob('NetCacheBaconRatingInfo',{'<Rating>k__BackingField':s,'<DuosRating>k__BackingField':d});
r=run({classes:cache(world(['A']),'dict',[ob('Other',{}),null,info(6543,7001)])}); t('own ratings',r[0].ratings&&r[0].ratings.solo===6543&&r[0].ratings.duos===7001,r);
r=run({classes:cache(world(['A']),'dict',[ob('Other',{})])}); t('no rating in the cache: null, list works',r[0].ratings===null&&r[0].players.length===1&&!r[0].problem,r);
r=run({classes:cache(world(['A']),'none',[])}); t('no services: null, list works',r[0].ratings===null&&r[0].players.length===1&&!r[0].problem,r);
w=cache(world(['A']),'dict',[info(9000,0)]); r=run({classes:w,ticks:12}); t('stays between reads',r.every(x=>x.ratings.solo===9000),r);

// heroes, places and who is out
function cards(w,recs,opt={}){const k=[null,...recs.map(x=>x[0]),null],loc=(s)=>s===null?null:ob('DbfLocValue',{m_currentLocaleValue:s}); k.len=opt.len||k.length; const v=[null,...recs.map(([,short,name])=>ob('CardDbfRecord',{m_shortName:loc(short),m_name:loc(name)})),null];
 return Object.assign(w,{GameDbf:{f:['s_index'],inst:ob('GameDbfIndex',{m_cardsByCardId:ob('Map',{keySlots:k,valueSlots:v,touchedSlots:k.length})})},GameDbfIndex:{f:['m_cardsByCardId']},Map:{f:['keySlots','valueSlots','touchedSlots']},CardDbfRecord:{f:['m_shortName','m_name']},DbfLocValue:{f:['m_currentLocaleValue']}});}
const lobby=[['A','H1',30,10,0],['B','H2',30,30,0],['C','H3',30,33,5],['D','H4',30,35,5],['E','H5',0,0,0],['F','H6',undefined,40,0]];
const recs=[['XX',null,'other'],['H1','Short','A long name'],['H2',null,'凯尔萨斯'],['H3','','Third'],['H4',null,null]];
r=run({classes:cards(world(lobby),recs)}); const p=r[0].players;
t('places follow the order of the game',p.map(x=>x.place).join()==='1,2,3,4,5,6',p);
t('hero names: short, normal, empty short, none',p.map(x=>x.hero||'-').join()==='Short,凯尔萨斯,Third,-,-,-',p);
t('out: health and armor used up, never without a known health',p.map(x=>+x.out).join()==='0,1,0,1,0,0',p);
r=run({classes:cards(world([[['A','H1',30,0],['B','H2',30,31]],[['C','H3',30,0],['D','H1',30,0]]],'Duos'),recs)}); t('duos: a team shares its place',r[0].players.map(x=>x.name+x.place+(+x.out)).join()==='A10,B11,C20,D20'&&r[0].mode==='duos',r);
r=run({classes:world(lobby)}); t('no card table: everything else works',r[0].players.length===6&&!r[0].players[0].hero&&r[0].players[1].out&&!r[0].problem,r);
w=world(lobby); w.PlayerLeaderboardCard.f=['m_overlay']; r=run({classes:w}); t('no hero field: the list still works',nm(r[0])==='A,B,C,D,E,F'&&r[0].players.every(x=>!x.out&&!x.hero)&&!r[0].problem,r);
w=cards(world(lobby),[]); r=run({classes:w}); const late=run({classes:cards(world([['A','H1',30,0]]),[]),ticks:20}); t('an unknown card does not stop the reading',late.length===20&&late.every(x=>x.players.length===1),late);
console.log(ok,'ok',bad,'failed'); process.exit(bad?1:0);
