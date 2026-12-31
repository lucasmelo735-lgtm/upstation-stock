const assert=require('node:assert/strict'),{chromium}=require('playwright'),path=require('node:path');
(async()=>{
const browser=await chromium.launch({...(process.env.CHROME_PATH?{executablePath:process.env.CHROME_PATH}:{}),headless:true,args:['--no-sandbox']});
try{
const p=await browser.newPage({viewport:{width:1440,height:950}});let errors=[];p.on('pageerror',e=>errors.push(e.message));
await p.goto('file://'+path.resolve(__dirname,'../index.html'));
const card=p.locator('.product-card').filter({hasText:'MP86956'});
await card.click();
await p.locator('#modal[open]').waitFor();
assert.match(await p.locator('#modal').textContent(),/A-01/);
await p.locator('.rack-cell.target').waitFor();
await p.locator('#quickPlus').click();
await p.locator('#quickOS').fill('OS 1234');
await p.getByRole('button',{name:'Confirmar retirada',exact:true}).click();
await p.getByText('Retirada registrada com sucesso!').waitFor();
assert.match(await card.textContent(),/6 un/);
await p.getByRole('button',{name:'Histórico',exact:true}).click();
await p.getByText('OS 1234',{exact:false}).first().waitFor();
await p.getByRole('button',{name:'Catálogo',exact:true}).click();
await p.setViewportSize({width:390,height:844});
assert.equal(await p.evaluate(()=>document.documentElement.scrollWidth>innerWidth),false);
await card.click(); await p.locator('#modal[open]').waitFor();
assert.equal(await p.locator('#modal').evaluate(el=>el.getBoundingClientRect().width<=innerWidth),true);
assert.deepEqual(errors,[]); console.log('OK: desktop e celular, catálogo, gaveta, retirada e histórico.');
}finally{await browser.close()}
})().catch(e=>{console.error(e);process.exit(1)})
