// Isolated mall-dev only. Run sequentially. No code, password or token is logged.
import assert from 'node:assert/strict'
import { spawnSync } from 'node:child_process'
import { randomBytes } from 'node:crypto'
import { readFileSync, mkdtempSync, rmSync } from 'node:fs'
import httpNode from 'node:http'
import https from 'node:https'
import { registerHooks, stripTypeScriptTypes } from 'node:module'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import { test, after } from 'node:test'

const root = new URL('../entry/src/main/ets/online/', import.meta.url)
const page = new URL('../pages/OnlinePage.ets',root)
const isApp = url => url === page.href || url?.startsWith(root.href)
// Execute the authored page handlers on the host. Declarative ArkUI
// markup, decorators and rendering are excluded from this test.
function handlers(text) {
  return text.replace(/\r\n/g,'\n').replace(/^  (?:@Builder\n  [^\n]+|build\(\) \{)\n[\s\S]*?^  \}$/gm,'')
    .replace(/@Watch\([^)]*\)/g,'')
    .replace(/@(Entry|Component|Observed|State|ObjectLink|Prop)\b/g,'')
    .replace(/^struct OnlinePage/m,'export class OnlinePage')
    .replace(/export struct /g,'export class ')
    .replace('new Scroller()','null')
}
const tmp = mkdtempSync(join(tmpdir(), 'mall-tls-'))
const key = join(tmp, 'test.key')
const cert = join(tmp, 'test.crt')
const made = spawnSync('openssl', ['req','-x509','-nodes','-newkey','rsa:2048','-days','1',
  '-subj','/CN=localhost','-addext','subjectAltName=IP:127.0.0.1','-keyout',key,'-out',cert])
assert.equal(made.status,0)
const ca = readFileSync(cert)
const relay = https.createServer({key:readFileSync(key), cert:ca}, (req,res) => {
  const target = httpNode.request({host:'127.0.0.1',port:18080,method:req.method,path:req.url,headers:req.headers},
    result => { res.writeHead(result.statusCode,result.headers); result.pipe(res) })
  target.on('error',()=>{res.writeHead(502);res.end()})
  req.pipe(target)
})
rmSync(tmp,{recursive:true})
await new Promise(resolve=>relay.listen(0,'127.0.0.1',resolve))
const origin = 'https://127.0.0.1:'+relay.address().port
let open = 0
export const http = {
  RequestMethod:{GET:'GET',POST:'POST',PUT:'PUT',DELETE:'DELETE'},HttpDataType:{STRING:1},
  createHttp() {
    open++
    return {
      request(url,options) {
        assert.ok(url.startsWith(origin+'/api/v1/'))
        assert.equal(options.usingCache,false)
        return new Promise((resolve,reject)=>{
          const r = https.request(url,{ca,method:options.method,headers:options.header},res=>{
            let result=''
            res.setEncoding('utf8')
            res.on('data',chunk=>result+=chunk)
            res.on('end',()=>resolve({responseCode:res.statusCode,result}))
          })
          r.on('error',reject)
          r.end(options.extraData)
        })
      },
      destroy(){open--}
    }
  }
}
globalThis.testNetworkKit=http
const hooks=registerHooks({
  resolve(specifier,context,next){
    if(isApp(context.parentURL)){
      if(specifier==='@kit.ArkTS')return {url:'data:text/javascript,import {randomUUID} from \'node:crypto\';export const util={generateRandomUUID:randomUUID}',shortCircuit:true}
      if(specifier==='@kit.ArkUI')return {url:'data:text/javascript,export const uiObserver={RouterPageState:{ON_PAGE_HIDE:1}}',shortCircuit:true}
      if(specifier==='@kit.NetworkKit')return {url:'data:text/javascript,export const http=globalThis.testNetworkKit',shortCircuit:true}
      if(specifier.startsWith('.'))return next(new URL(specifier+'.ets',context.parentURL).href,context)
    }
    return next(specifier,context)
  },
  load(url,context,next){
    if(!isApp(url))return next(url,context)
    return {format:'module',shortCircuit:true,source:stripTypeScriptTypes(handlers(readFileSync(new URL(url),'utf8')))}
  }
})
after(()=>{relay.close();hooks.deregister();assert.equal(open,0)})
const {Client,endpoint}=await import(new URL('Client.ets',root))
const {Shop,preview}=await import(new URL('Shop.ets',root))
const rand=()=>randomBytes(12).toString('hex')
function mail(email,role,invite=false){
  const result=spawnSync('python3',['-B','-c',invite ?
    'from acceptance import issue;import sys;print(issue(sys.argv[1]))' :
    'from acceptance import message;import sys;print(message(sys.argv[1],"Mall "+sys.argv[2]+" verification"))',
    email,role],{cwd:new URL('../../server/tests/',import.meta.url),encoding:'utf8'})
  if(result.status!==0)throw Error('isolated test mailbox failed')
  return result.stdout.trim()
}
async function account(role,email=rand()+'@example.test'){
  const c=new Shop()
  c.configure(origin)
  const password=rand()
  const invite=role==='admin'?mail(email,role,true):''
  await c.sendCode(role,email)
  await c.register(role,email,password,mail(email,role),invite)
  const me=await c.login(role,email,password)
  assert.equal(me.role,role)
  assert.equal(me.email,email)
  return c
}
test('HTTPS registration, role login, authenticated me and logout',async()=>{
  for(const url of ['http://localhost','https://name@host','https://host/path'])assert.throws(()=>endpoint(url))
  const email=rand()+'@example.test'
  for(const role of ['buyer','seller','admin']){
    const client=await account(role,email)
    assert.throws(()=>client.configure('https://example.test'))
    await client.logout()
    assert.equal(client.who.id,0)
    await assert.rejects(client.request('GET','/me'),{status:401})
  }
})

const wait=ms=>new Promise(resolve=>setTimeout(resolve,ms))
async function resultOf(read,done) {
  for(let n=0;n<60;n++){
    const value=await read()
    if(done(value))return value
    await wait(300)
  }
  throw Error('worker timeout')
}
test('online role workspaces use the real cart, receipts, fulfillment and moderation API',async()=>{
  const [buyer,other,seller,second,admin]=await Promise.all(['buyer','buyer','seller','seller','admin'].map(role=>account(role)))
  const listing={name:rand(),category:rand(),description:'样品',stock:12,price_cents:1100}
  const products=[]
  for(let i=0;i<7;i++){
    const shop=i===1?second:seller
    const pid=await shop.saveProduct(0,{...listing,name:rand(),price_cents:1100+i*10})
    await shop.publish(pid,true)
    products.push(pid)
  }
  const [x,y]=products
  await seller.publish(x,false)
  await assert.rejects(buyer.view(x),{status:404})
  await seller.saveProduct(x,listing)
  await seller.publish(x,true)
  await assert.rejects(second.saveProduct(x,listing),{status:404})
  assert.equal((await buyer.products(listing.name,listing.category))[0].id,x)
  for(const id of products)await buyer.view(id)
  await buyer.view(y)
  assert.deepEqual((await buyer.recent()).map(p=>p.id),[y,...products.slice(2).reverse()])
  assert.deepEqual(await other.recent(),[])
  assert.deepEqual((await buyer.similar(x)).map(p=>p.id),products.slice(1))
  await buyer.star(x,true)
  assert.equal((await buyer.favorites())[0].id,x)
  assert.equal((await other.favorites()).length,0)
  await buyer.star(x,false)
  assert.equal((await buyer.notes(x,false)).favorite,false)
  const home={recipient:'测试买家',phone:'13800000000',detail:'测试地址',is_default:true}
  const addr=await buyer.saveAddress(home)
  await buyer.saveAddress({...home,id:addr,detail:'第二处'})
  assert.equal((await buyer.addresses())[0].detail,'第二处')
  assert.deepEqual(await other.addresses(),[])
  await buyer.add(x)
  await buyer.add(y)
  const stale=await buyer.cart()
  await buyer.update(y,0,false)
  await assert.rejects(buyer.batch('delete_selected',stale.cart_version),{code:'cart_changed'})
  const selected=await buyer.cart()
  const draft=preview(selected,addr)
  await buyer.add(x)
  await assert.rejects(buyer.checkout(draft,rand()),{code:'cart_changed'})
  const first=await buyer.checkout(preview(await buyer.cart(),addr),rand())
  assert.deepEqual((await buyer.cart()).items.map(p=>p.product_id),[y])
  await buyer.cancel(first)
  await assert.rejects(buyer.pay(first),{code:'recheckout_required'})
  await buyer.add(x)
  await buyer.batch('clear_selection',(await buyer.cart()).cart_version)
  assert.throws(()=>preview({...selected,items:[]},addr))
  await buyer.batch('select_all',(await buyer.cart()).cart_version)
  const both=preview(await buyer.cart(),addr)
  const key=rand()
  const rid=await buyer.enqueue(both,key)
  assert.equal(await buyer.enqueue(both,key),rid)
  await assert.rejects(other.receipt(rid),{status:404})
  const receipt=await resultOf(()=>buyer.receipt(rid),r=>r.state!=='queued')
  assert.equal(receipt.state,'created')
  const oid=receipt.order_id
  const order=await buyer.order(oid)
  assert.equal(order.total_cents,2210)
  assert.equal(order.seller_orders.length,2)
  assert.equal(order.address.detail,'第二处')
  await buyer.pay(oid)
  const child=order.seller_orders.find(s=>s.seller_id===seller.who.id).id
  assert.equal((await seller.parcel(child)).status,'paid')
  await assert.rejects(second.ship(child,'A'),{status:404})
  await assert.rejects(buyer.review(x,child,5,'合成评价'),{status:404})
  await seller.ship(child,'A')
  await buyer.receive(oid,child)
  assert.equal((await buyer.notes(x,false)).eligible_id,child)
  await assert.rejects(other.review(x,child,5,'合成评价'),{status:404})
  await buyer.review(x,child,5,'合成评价')
  await assert.rejects(buyer.review(x,child,5,'合成评价'),{status:409})
  assert.equal((await buyer.notes(x,true)).reviews[0].rating,5)
  const timeline=(await buyer.order(oid)).seller_orders.find(s=>s.id===child).timeline
  assert.deepEqual(timeline.map(e=>e.event),['created','paid','shipped','completed'])
  await buyer.add(x)
  await buyer.batch('delete_selected',(await buyer.cart()).cart_version)
  assert.equal((await buyer.cart()).items.length,0)
  await buyer.removeAddress(addr)
  assert.equal((await buyer.addresses()).length,0)
  await assert.rejects(buyer.summary('buyer',buyer.who.id),{status:403})
  assert.ok((await admin.summary('buyer',buyer.who.id)).masked_email.includes('***'))
  assert.equal((await admin.summary('buyer',buyer.who.id)).email,buyer.who.email)
  assert.equal((await admin.accountByEmail('buyer',buyer.who.email.toUpperCase())).id,buyer.who.id)
  await assert.rejects(buyer.accountByEmail('buyer',buyer.who.email),{status:403})
  assert.ok(!('address' in await admin.summary('order',oid)))
  assert.equal((await admin.audit('order',oid)).records[0].action,'view_order')
  await admin.moderate('product',x,'takedown','测试下架')
  assert.equal((await admin.summary('product',x)).status,'blocked')
  await assert.rejects(seller.publish(x,true),{status:409})
  const sid=second.who.id
  let cleared=false
  second.onClear=()=>{cleared=true}
  await admin.moderate('seller',sid,'ban','测试封禁')
  await assert.rejects(second.orders(),{status:401})
  assert.equal(second.who.id,0)
  assert.ok(cleared)
  await admin.moderate('seller',sid,'unban','测试解封')
  await resultOf(()=>buyer.order(oid),o=>o.status==='partial_invalid')
  for(const c of [seller,buyer,other,admin])await c.logout()
})

test('entry route and authored handler state across checkout, logout, identity switch and 401',async()=>{
  const main = new URL('../entry/src/main/',import.meta.url)
  const read = name=>readFileSync(new URL(name,main),'utf8')
  assert.match(read('ets/entryability/EntryAbility.ets'),/loadContent\('pages\/OnlinePage'/)
  assert.deepEqual(JSON.parse(read('resources/base/profile/main_pages.json')).src,['pages/OnlinePage'])
  assert.ok(JSON.parse(read('module.json5')).module.requestPermissions.some(p=>p.name==='ohos.permission.INTERNET'))
  const {OnlinePage}=await import(page)
  const {Catalog}=await import(new URL('Catalog.ets',root))
  const {AddressBook,Basket}=await import(new URL('Basket.ets',root))
  const {Orders}=await import(new URL('Orders.ets',root))
  const {SellerCatalog,AdminDesk}=await import(new URL('Management.ets',root))
  const entry=new OnlinePage()
  const ui=entry.ui
  const ready=async()=>{await resultOf(async()=>!ui.busy,Boolean)}
  function component(ctor){const view=new ctor();view.ui=ui;return view}
  const shared=rand()+'@example.test'
  entry.origin=origin
  for(const role of ['seller','buyer','admin']){
    entry.choose(role)
    entry.signup=true
    entry.email=shared
    const pwd=rand()
    entry.password=pwd
    entry.send()
    await ready()
    entry.code=mail(shared,role)
    if(role==='admin')entry.invite=mail(shared,role,true)
    entry.submit()
    await ready()
    assert.equal(entry.signup,false)
    assert.equal(entry.password.length+entry.invite.length+entry.code.length,0)
    entry.password=pwd
    entry.submit()
    await ready()
    assert.equal(ui.role,role)
    if(role==='seller'){
      const shop=component(SellerCatalog)
      shop.name=rand();shop.category=rand();shop.amount='13.08';shop.stock='5'
      shop.save()
      await ready()
      assert.equal(shop.rows[0].price_cents,1308)
      await ui.api.publish(shop.rows[0].id,true)
      entry.fixture=shop.rows[0].id
    }
    if(role==='buyer'){
      const catalog=component(Catalog)
      catalog.open(entry.fixture)
      await ready()
      assert.equal(catalog.product.id,entry.fixture)
      await ui.api.add(entry.fixture)
      const book=component(AddressBook)
      book.name='合成用户';book.phone='13800000000';book.detail='教学地址'
      book.save()
      await ready()
      const basket=component(Basket)
      basket.aboutToAppear()
      await ready()
      basket.prepare('普通')
      await ready()
      assert.equal(basket.confirm,'普通')
      basket.submit()
      await ready()
      assert.equal(ui.tab,'订单')
      const orders=component(Orders)
      orders.aboutToAppear()
      await ready()
      assert.equal(orders.order.total_cents,1308)
      entry.buyer=ui.api.who.id
    }
    if(role==='admin'){
      const admin=component(AdminDesk)
      admin.kind='buyer';admin.numberText=String(entry.buyer)
      admin.query()
      await ready()
      assert.ok(admin.summary.masked_email.includes('***'))
      // A revoked session is observed through the same authenticated read.
      await ui.api.request('POST','/logout')
      ui.receiptId='123'
      admin.query()
      await ready()
      assert.equal(ui.role,'')
      assert.equal(ui.receiptId,'')
      assert.equal(ui.api.who.id,0)
    }else{
      ui.receiptId='123'
      entry.leave()
      await ready()
      assert.equal(ui.role,'')
      assert.equal(ui.receiptId,'')
    }
  }
})
