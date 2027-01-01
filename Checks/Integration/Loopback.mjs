// Isolated test of the real relay and a rate-limited WebSocket in both directions.
// No public listener, credentials, real desktop, microphone or Skydive process.
import { createRelay } from '../../Relay/src/relay.ts';
import { randomBytes } from 'node:crypto';
import { spawn } from 'node:child_process';
import { createServer, connect } from 'node:net';
import { Transform } from 'node:stream';
import { fileURLToPath } from 'node:url';
import { once } from 'node:events';
import { existsSync } from 'node:fs';
import { join } from 'node:path';

const [sim,dir,rate='11000',...options] = process.argv.slice(2);
const speed = Number(rate);
if (!sim || !dir || !Number.isInteger(speed) || speed < (options.includes('--reading') ? 1000 : 3000)) throw Error('Expected simulator, private folder and bytes/sec');
const rtt = Number(options.find(x=>x.startsWith('--rtt='))?.split('=')[1] ?? 0);
if (!Number.isInteger(rtt) || rtt < 0 || rtt > 1000) throw Error('Expected RTT in ms (0–1000)');
// Propagation follows serialisation. Each chunk can be in flight while
// subsequent chunks are transmitted; don't add one RTT per TCP write.
function propagation() {
  let pending = 0, flush;
  return new Transform({
    transform(chunk,_,done) {
      pending++;
      setTimeout(()=>{
        if (!this.destroyed) this.push(chunk);
        if (!--pending && flush) flush();
      },rtt/2);
      done();
    },
    flush(done) {
      if (pending) flush=done;
      else done();
    }
  });
}
const cell = options.includes('--cell');
if (cell && !(options.includes('--metered') && options.includes('--reading'))) throw Error('Expected --metered --reading');
const trickle = options.includes('--reading') && speed <= 6000;
const drop = (cell || options.includes('--drop')) && options.includes('--reading');
const dropAt = cell ? 12000 : Number(options.find(x=>x.startsWith('--drop-at='))?.split('=')[1] ?? 3500);
if (!Number.isInteger(dropAt) || dropAt < 500 || (!cell && dropAt > 6000)) throw Error('Expected drop time in ms (500–6000)');
let firstPicture = null, slowed = false, restored = false;
function currentSpeed(count) {
  if (!drop) return speed;
  if (firstPicture === null && count > 900) firstPicture = performance.now();
  const high = cell ? 720000 : 32000;
  if (firstPicture === null || performance.now()-firstPicture < dropAt) return high;
  if (performance.now()-firstPicture < dropAt+(cell ? 7500 : 6000)) {
    if (!slowed) console.log('Link reduced to',speed,'bytes/s');
    slowed = true;
    return speed;
  }
  if (!restored) console.log('Link restored to',high,'bytes/s');
  restored = true;
  return high;
}
// After actual pointer motion, interrupt only downstream video, replies and
// pings. Do not close the socket. The production relay never sees this hook.
const interruption = options.includes('--handoff') && options.includes('--reading');
const blackout = options.includes('--blackout');
const uplink = options.includes('--uplink');
if ((uplink || blackout) && !interruption) throw Error('Expected --reading --handoff');
const hold = blackout ? 9800 : 4100;
const marker = join(dir,'pause-link');
if (interruption && existsSync(marker)) throw Error('Run with a fresh private directory');
let interrupted = false, delivered = false;
const host='127.0.0.1';
const token=randomBytes(32).toString('hex');
const relay=createRelay({ token, pingMs:8000,log:line=>{ if(line.startsWith('call ended')) console.log(line); } });
relay.server.listen(0,host);
await once(relay.server,'listening');
const sockets=new Set();
const proxy=createServer(client=>{
  const upstream=connect(relay.server.address().port,host);
  const close=()=>{ client.destroy(); upstream.destroy(); sockets.delete(client); };
  sockets.add(client);
  for (const sock of [client,upstream]) {
    sock.setNoDelay(true);
    sock.on('error',close);
    sock.on('close',close);
  }
  client.pipe(upstream);
  let phone = false, header = '';
  function role(data) {
    // Limit parsing to the loopback test handshake. Nothing is logged.
    header += data.toString('latin1',0,Math.min(4096-header.length,data.length));
    if (header.includes('\r\n\r\n') || header.length >= 4096) {
      phone = /^X-Relay-Role:\s*phone\s*$/im.test(header.split('\r\n\r\n')[0]);
      header = '';
      client.off('data',role);
    }
  }
  if (interruption) client.on('data',role);
  // Relay-to-endpoint pacing on both sockets exercises both media directions.
  const pace=new Transform({transform(chunk,_,done){
    const transmit = Math.max(1,Math.ceil(chunk.length*1000/currentSpeed(chunk.length)));
    if (interruption && !interrupted && phone !== uplink && existsSync(marker)) {
      interrupted = true;
      console.log('Holding phone',uplink?'uplink':'downlink','for',hold,'ms');
      setTimeout(()=>{ delivered=true; done(null,chunk); },hold+transmit);
    } else setTimeout(()=>done(null,chunk),transmit);
  }});
  const fed=upstream.pipe(pace);
  (rtt ? fed.pipe(propagation()) : fed).pipe(client);
});
proxy.listen(0,host);
await once(proxy,'listening');
console.log('Loopback relay throughput limit',speed,'bytes/s per endpoint, RTT',rtt,'ms');
const runner=fileURLToPath(new URL('./run.py',import.meta.url));
const address='ws://'+host+':'+proxy.address().port+'/skyport/v2/meet';
try {
  const child=spawn('python3',['-u',runner,sim,dir,address,...(trickle ? ['--trickle'] : []),...options.filter(x=>['--zoom','--cell','--blackout','--metered','--waiting','--handoff','--long','--discover','--stress','--keyboard','--fields','--navigation','--reading','--burst','--drag','--drag-ui','--endurance'].includes(x))],
    {stdio:['pipe','inherit','inherit']});
  child.stdin.end(token+'\n');
  const [code]=await once(child,'exit');
  if (interruption && code === 0 && (!interrupted || (!blackout && !delivered))) throw Error('Interruption was not exercised');
  if (drop && code === 0 && !(slowed && restored)) throw Error("Rate profile did not complete");
  process.exitCode=code ?? 1;
} finally {
  for (const socket of sockets) socket.destroy();
  proxy.close();
  await relay.close();
}
