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
    if(context.parentURL?.startsWith(root.href)){
      if(specifier==='@kit.NetworkKit')return {url:'data:text/javascript,export const http=globalThis.testNetworkKit',shortCircuit:true}
      if(specifier.startsWith('./'))return next(new URL(specifier+'.ets',root).href,context)
    }
    return next(specifier,context)
  },
  load(url,context,next){
    if(!url.startsWith(root.href))return next(url,context)
    return {format:'module',shortCircuit:true,source:stripTypeScriptTypes(readFileSync(new URL(url),'utf8'))}
  }
})
after(()=>{relay.close();hooks.deregister();assert.equal(open,0)})
const {Client,endpoint}=await import(new URL('Client.ets',root))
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
  const c=new Client()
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
