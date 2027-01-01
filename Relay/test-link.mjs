// Read the relay token on stdin. Only synthetic, random buffers are exchanged.
import {WebSocket} from 'ws'
import {randomBytes} from 'node:crypto'
import {once} from 'node:events'
import {readFileSync} from 'node:fs'
import assert from 'node:assert/strict'
const token=readFileSync(0,'utf-8').trim()
assert(token.length>=32)
const url = process.argv[2]
const key=randomBytes(32).toString('hex')
const connect=(role,secret=token) => new WebSocket(url,{handshakeTimeout:8000,perMessageDeflate:false,
  headers:{'X-Relay-Version':'1','X-Relay-Meeting':key,'X-Relay-Role':role,'X-Relay-Token':secret}})
const alarm=setTimeout(()=>{console.error('timeout');process.exit(2)},22000)
const signedOut=connect('phone','fake-secret-here')
signedOut.on('error',()=>{})
const [,response]=await once(signedOut,'unexpected-response')
assert.equal(response.statusCode,401)
signedOut.terminate()
console.log('PASS rejected invalid token')
const mac=connect('mac')
await once(mac,'open')
const joined=once(mac,'message')
const phone=connect('phone')
await once(phone,'open')
assert.equal(String((await joined)[0]),'joined')
console.log('PASS TLS + WebSocket + join')
async function transmit(a,b,bytes) {
 const result=once(b,'message')
 const body=randomBytes(bytes)
 a.send(body)
 const [got,binary]=await result
 assert(binary && got.equals(body))
}
for (const n of [24,960,10240,300000]) {
 const t=Date.now()
 await transmit(mac,phone,n)
 await transmit(phone,mac,1024)
 console.log('PASS round trip',n,'+',1024,Date.now()-t,'ms')
}
const peerLeft=once(mac,'close')
phone.close()
const [code]=await peerLeft
console.log('peer closed',code)
clearTimeout(alarm)
