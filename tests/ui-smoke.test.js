// DOM harness: tests real UI logic but not CSS layout.
const vm=require('node:vm'),fs=require('node:fs'),assert=require('node:assert/strict');
const entries=new Map(),storage=()=>{let d=new Map();return {getItem:k=>d.get(k)||null,setItem:(k,v)=>d.set(k,''+v),removeItem:k=>d.delete(k)}};
function el(s){if(!entries.has(s))entries.set(s,{innerHTML:'',textContent:'',hidden:false,open:false,focus(){},setSelectionRange(){},showModal(){this.open=true},close(){this.open=false},classList:{toggle(){},add(){},remove(){}}});return entries.get(s)}
const ctx=vm.createContext({console,localStorage:storage(),sessionStorage:storage(),document:{querySelector:el,querySelectorAll:()=>[],body:el('body'),addEventListener(){},activeElement:null},window:{addEventListener(){}},setTimeout:()=>0,clearTimeout(){},setInterval(){},crypto:require('node:crypto').webcrypto,URL,Date});
for(const f of ['config','core','catalog','ui'])vm.runInContext(fs.readFileSync(__dirname+'/../src/'+f+'.js','utf8'),ctx);
(async()=>{await new Promise(r=>setImmediate(r));assert.match(el('#content').innerHTML,/MP86956/);assert.match(el('#content').innerHTML,/product-card/);assert.doesNotMatch(el('#content').innerHTML,/Minha retirada|Adicionar à cesta/);
vm.runInContext("detail(data.items.find(i=>i.code==='MP86956').id)",ctx);assert.match(el('#modal').innerHTML,/A-01/);assert.match(el('#modal').innerHTML,/rack-cell\s+target/);assert.match(el('#modal').innerHTML,/Número da OS/);assert.match(el('#modal').innerHTML,/Técnico demo/);
await vm.runInContext("(async()=>{let i=data.items.find(i=>i.code==='MP86956');await executeQuick(quickPayload(i,'withdraw_direct',{qty:2,os:'1234',internal:false},S.uid()))})()",ctx);
assert.equal(vm.runInContext("data.items.find(i=>i.code==='MP86956').qty",ctx),6);assert.equal(vm.runInContext("data.moves[0].actor",ctx),'Técnico demo');assert.equal(vm.runInContext("data.moves[0].os",ctx),'1234');assert.equal(vm.runInContext("pendingQuick",ctx),null);vm.runInContext("goto('history')",ctx);assert.match(el('#content').innerHTML,/1234/);
console.log('OK: catálogo, abertura direta, gaveta em destaque, retirada, histórico e limpeza de pendência (DOM simulado).');
})().catch(e=>{console.error(e);process.exit(1)})
