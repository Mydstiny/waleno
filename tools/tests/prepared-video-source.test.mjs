import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { stripTypeScriptTypes } from 'node:module';
import { runInNewContext } from 'node:vm';
import test from 'node:test';

const source=readFileSync(new URL('../../entry/src/main/ets/services/PreparedVideoSourceService.ets',import.meta.url),'utf8');
const code=stripTypeScriptTypes(source.replace(/^import .*;\n/gm,'').replace(/^export /gm,''))+
  '\n({prepareVideoSource,PreparedVideoError});';
const hdr={ok:true,prepared:true,code:'colorPrepared',message:'',timelineOffsetUs:2002000,
  firstSourcePtsUs:2002000,lastSourcePtsUs:4766767,frames:84,surfaceFrames:84,convertedFrames:84,encodedFrames:84,cleanupError:0};
function runtime(worker=async()=>({...hdr})) {
  let version=1,cancelled=false;
  const removed=[],calls=[];
  const api=runInNewContext(code,{
    movingnapi:{prepareVideoColor:async options=>{calls.push(options);return await worker(options);}},
    fileIo:{statSync:path=>path.startsWith('/cache/')?{size:4096}:
      {isFile:()=>true,ino:9,size:999,mtime:version,ctime:version}},
    movingPhotoWorkDir:()=>'/cache/movingphoto',removeWorkFile:(_ctx,path)=>removed.push(path),
  });
  return {...api,calls,removed,run:()=>api.prepareVideoSource({},'/owned/source.mp4',2301,4709,true,()=>cancelled),
    cancel:()=>{cancelled=true;},replace:()=>{version++;}};
}

test('one HDR source lease preserves original identity and sub-millisecond source times, and releases only its own file',async()=>{
  const r=runtime();const lease=await r.run();
  assert.equal(lease.toneMapped,true);assert.equal(lease.timelineOffsetUs,2002000);
  assert.equal(lease.originalPath,'/owned/source.mp4');assert.equal(lease.current(),true);
  assert.equal(r.calls.length,1);assert.equal(r.calls[0].keepAudio,true);
  assert.deepEqual([r.calls[0].startMs,r.calls[0].endMs],[2301,4709]);
  lease.release({});lease.release({});assert.deepEqual(r.removed,[r.calls[0].dstPath]);
  r.replace();assert.equal(lease.current(),false);
});

test('SDR returns the original source and never takes ownership of a destination pathname',async()=>{
  const r=runtime(async()=>({ok:true,prepared:false,code:'sourceReady',timelineOffsetUs:0}));
  const lease=await r.run();assert.equal(lease.path,'/owned/source.mp4');assert.equal(lease.toneMapped,false);
  lease.release({});assert.deepEqual(r.removed,[]);
});

test('cancellation waits for the original native worker before removing a successfully owned temporary',async()=>{
  let finish;const r=runtime(()=>new Promise(resolve=>{finish=resolve;}));
  const pending=r.run();r.cancel();assert.deepEqual(r.removed,[]);
  finish({...hdr});await assert.rejects(pending,/取消/);
  assert.deepEqual(r.removed,[r.calls[0].dstPath]);
});

test('source replacement and invalid timestamp receipts reject and clean completed HDR output',async()=>{
  let r;r=runtime(async()=>{r.replace();return {...hdr};});await assert.rejects(r.run(),/变化/);
  assert.deepEqual(r.removed,[r.calls[0].dstPath]);
  for(const bad of [{timelineOffsetUs:2301001},{frames:80001},{cleanupError:1},{lastSourcePtsUs:2300000},
    {firstSourcePtsUs:2001999},{lastSourcePtsUs:4809000},{convertedFrames:83},{encodedFrames:83},{surfaceFrames:85}]) {
    const x=runtime(async()=>({...hdr,...bad}));await assert.rejects(x.run(),/不完整/);
    assert.deepEqual(x.removed,[x.calls[0].dstPath]);
  }
});

test('native destination collisions and failed jobs never authorize deleting an unowned file',async()=>{
  const r=runtime(async()=>({ok:false,prepared:false,code:'outputCreateFailed',message:'无法创建HDR临时文件'}));
  await assert.rejects(r.run(),/无法创建/);assert.deepEqual(r.removed,[]);
  const early=runtime();early.cancel();await assert.rejects(early.run(),/取消/);assert.equal(early.calls.length,0);
});
