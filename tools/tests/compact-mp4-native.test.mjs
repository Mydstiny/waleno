import assert from 'node:assert/strict';
import { spawnSync } from 'node:child_process';
import { readFileSync, writeFileSync, existsSync, mkdtempSync, rmSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { fileURLToPath } from 'node:url';
import { before, after, test } from 'node:test';
import { loadEtsModule } from './ets-module.mjs';
const { averageVideoBitrate } = await loadEtsModule(new URL('../../entry/src/main/ets/model/Mp4AverageBitrate.ets',import.meta.url).pathname);
const compiler = ['clang++','g++'].find(c => spawnSync(c,['--version']).status===0);
const available = compiler && ['ffmpeg','ffprobe'].every(c => spawnSync(c,['-version']).status===0);
let dir, cli, source;
function command(name,args) {
 const r=spawnSync(name,args,{encoding:'utf8',timeout:30000,maxBuffer:4*1024*1024});assert.equal(r.status,0,r.stderr);return r.stdout;
}
function boxes(buffer, start=0,end=buffer.length) {
 const out=[];for(let p=start;p<end;) {let n=buffer.readUInt32BE(p),h=8;if(n===1){n=Number(buffer.readBigUInt64BE(p+8));h=16;}if(n===0)n=end-p;assert(n>=h&&p+n<=end);out.push({kind:buffer.toString('ascii',p+4,p+8),start:p,payload:p+h,end:p+n});p+=n;}return out;
}
function at(buffer,path) {let range={payload:0,end:buffer.length};for(const kind of path.split('/'))range=boxes(buffer,range.payload,range.end).find(b=>b.kind===kind);return range;}
function info(path) {return JSON.parse(command('ffprobe',['-v','error','-show_streams','-of','json',path])).streams[0];}
function decode(path,extra=[]) {return command('ffmpeg',['-v','error',...extra,'-i',path,'-an','-vf','scale=32:24','-f','framemd5','-']).split('\n').filter(l=>l&&!l.startsWith('#')).map(l=>l.split(',').at(-1).trim());}
before(()=>{
 if(!available)return;dir=mkdtempSync(join(tmpdir(),'wpe-compact-native-'));cli=join(dir,'cli');source=join(dir,'cycle.mp4');
 writeFileSync(join(dir,'cli.cpp'),`#include "compact_mp4_repeat.h"
#include <iostream>
int main(int n,char **v){if(n<5)return 2;int calls=0;int cancel=n>5?std::stoi(v[5]):-1;
auto r=movingclip::CompactRepeatMp4(v[1],v[2],std::stoll(v[3]),std::stod(v[4]),[&]{return cancel>=0&&++calls>=cancel;},n>6?std::stoi(v[6]):0,n>7?std::stoi(v[7]):0);
std::cout<<int(r.status)<<" "<<r.frames<<" "<<r.durationMs<<"\\n";return 0;}`);
 const native=fileURLToPath(new URL('../../entry/src/main/cpp/movingphoto/',import.meta.url));
 command(compiler,['-std=c++17','-Wall','-Wextra','-I',native,join(dir,'cli.cpp'),join(native,'compact_mp4_repeat.cpp'),'-o',cli]);
 command('ffmpeg',['-v','error','-f','lavfi','-i','testsrc2=s=64x48:r=30:d=1','-an','-c:v','libx264','-bf','0','-g','15','-threads','1','-video_track_timescale','90000','-y',source]);
});
after(()=>{if(dir)rmSync(dir,{recursive:true,force:true});});
function build(name,duration=2500,src=source,fps=30,cancel) {const target=join(dir,name+'.mp4');const args=[src,target,String(duration),String(fps)];if(cancel!==undefined)args.push(String(cancel));return {target,result:command(cli,args).trim().split(' ').map(Number)};}
test('native compact writer independently decodes full and partial periods with honest tables', {skip:!available},()=>{
 const original=decode(source);
 for(const duration of [500,2500,5000]) {
  const {target,result}=build('repeat-'+duration,duration);assert.deepEqual(result,[0,duration*30/1000,duration]);
  const frames=decode(target);assert.equal(frames.length,duration*30/1000);
  frames.forEach((hash,i)=>assert.equal(hash,original[i%30]));
  const s=info(target);assert.equal(Number(s.nb_frames),frames.length);assert.equal(s.r_frame_rate,'30/1');
  const b=readFileSync(target),co=at(b,'moov/trak/mdia/minf/stbl/stco');
  const count=b.readUInt32BE(co.payload+4),offset=b.readUInt32BE(co.payload+8);
  for(let i=0;i<count;i++)assert.equal(b.readUInt32BE(co.payload+8+i*4),offset);
  assert(readFileSync(target).length<readFileSync(source).length+4096);
 }
});
test('quantized 1/1000 CFR accepts only a checked frame grid and preserves every repeated sample', {skip:!available},()=>{
 const rounded = join(dir,'rounded-grid.mp4');
 command('ffmpeg',['-v','error','-f','lavfi','-i','testsrc2=s=64x48:r=30:d=1','-an','-c:v','libx264',
  '-bf','0','-g','15','-threads','1','-video_track_timescale','1000','-y',rounded]);
 const target = join(dir,'rounded-repeated.mp4');
 const result = command(cli,[rounded,target,'2500','30','-1','30','75']).trim().split(' ').map(Number);
 assert.deepEqual(result,[0,75,2500]);
 const original = decode(rounded);
 const samples = decode(target);
 assert.equal(samples.length,75);
 samples.forEach((hash,index)=>assert.equal(hash,original[index%30]));
 assert.equal(info(target).r_frame_rate,'30/1');
 assert.equal(build('unverified-quantized',2500,rounded,30).result[0],1);

 const content = Buffer.from(readFileSync(rounded)), stts = at(content,'moov/trak/mdia/minf/stbl/stts');
 assert.ok(content.readUInt32BE(stts.payload+4)>1,'fixture has different rounded deltas');
 const first = content.readUInt32BE(stts.payload+12), second = content.readUInt32BE(stts.payload+20);
 content.writeUInt32BE(second,stts.payload+12);
 content.writeUInt32BE(first,stts.payload+20);
 const vfr = join(dir,'uneven-sequence.mp4');
 writeFileSync(vfr,content);
 const unavailable = join(dir,'uneven-output.mp4');
 const declined = command(cli,[vfr,unavailable,'2500','30','-1','30','75']).trim().split(' ').map(Number);
 assert.notEqual(declined[0],0);
 assert.equal(existsSync(unavailable),false);
});

test('compressed reuse refuses a cycle whose muxed sample count differs from the encoded input count', {skip:!available},()=>{
 for(const expected of [29,30,31]) {
  const target=join(dir,'expected-'+expected+'.mp4');
  const result=command(cli,[source,target,'5000','30','-1',String(expected)]).trim().split(' ').map(Number);
  assert.equal(result[0]===0,expected===30);assert.equal(existsSync(target),expected===30);
 }
});
test('explicit checked frame endpoints prevent millisecond rounding from adding a frame', {skip:!available},()=>{
 const target=join(dir,'rounded-end.mp4');
 const result=command(cli,[source,target,'6667','30','-1','30','200']).trim().split(' ').map(Number);
 assert.deepEqual(result,[0,200,6666]);
 const frames=decode(target),original=decode(source);assert.equal(frames.length,200);
 frames.forEach((hash,i)=>assert.equal(hash,original[i%30]));
 assert.equal(Number(info(target).nb_frames),200);
 for(const count of ['0','-1','199','201','5184001']) {
  const p=join(dir,'invalid-count-'+count+'.mp4');
  const r=command(cli,[source,p,'6667','30','-1','30',count]).trim().split(' ').map(Number);
  // Zero retains the public legacy ceil-duration behavior; incompatible explicit counts fail closed.
  assert.equal(r[0]===0,count==='0');assert.equal(existsSync(p),count==='0');
 }
});
test('24-hour logical duration widens all90kHz duration fields and last seek decodes correct cycle', {skip:!available},()=>{
 const b=Buffer.from(readFileSync(source)),mv=at(b,'moov/mvhd'),tk=at(b,'moov/trak/tkhd');
 b.writeUInt32BE(90000,mv.payload+12);b.writeUInt32BE(90000,mv.payload+16);b.writeUInt32BE(90000,tk.payload+20);
 const ninety=join(dir,'ninety.mp4');writeFileSync(ninety,b);
 const {target,result}=build('day',86400000,ninety);assert.deepEqual(result,[0,2592000,86400000]);
 const output=readFileSync(target);for(const path of ['moov/mvhd','moov/trak/tkhd','moov/trak/mdia/mdhd']) assert.equal(output[at(output,path).payload],1);
 const stream=info(target);assert.equal(Number(stream.nb_frames),2592000);assert.equal(Number(stream.duration),86400);
 assert.deepEqual(decode(target,['-sseof','-1']),decode(source));
});
test('malformed, reordered, wrong-rate and excessive inputs fail without output or temp remnants', {skip:!available},()=>{
 const b=readFileSync(source),mutations=[];
 for(const [path,relative,value] of [['moov/trak/mdia/minf/stbl/stts',12,0],['moov/trak/mdia/minf/stbl/stsz',8,0xffffffff],['moov/trak/mdia/minf/stbl/stco',8,0xffffffff]]) {
  const d=Buffer.from(b);d.writeUInt32BE(value,at(d,path).payload+relative);mutations.push(d);
 }
 mutations.push(b.subarray(0,b.length-1));
 for(let i=0;i<mutations.length;i++) {const src=join(dir,'bad'+i);writeFileSync(src,mutations[i]);const r=build('badout'+i,2000,src);assert.notEqual(r.result[0],0);assert.equal(existsSync(r.target),false);assert.equal(existsSync(r.target+'.compact.tmp'),false);}
 const reordered=join(dir,'bframes.mp4');command('ffmpeg',['-v','error','-f','lavfi','-i','testsrc2=s=64x48:r=30:d=1','-c:v','libx264','-bf','2','-threads','1','-y',reordered]);
 for(const r of [build('wrong-rate',2000,source,60),build('over-day',86400001),build('b-output',2000,reordered)]) {assert.notEqual(r.result[0],0);assert.equal(existsSync(r.target),false);}
});
test('cancellation and preexisting temporary files never leak, overwrite or report success', {skip:!available},()=>{
 for(const count of [0,3,7]) {const r=build('cancel-'+count,10000,source,30,count);assert.equal(r.result[0],3);assert.equal(existsSync(r.target),false);assert.equal(existsSync(r.target+'.compact.tmp'),false);}
 const path=join(dir,'occupied.mp4.compact.tmp');writeFileSync(path,'preserve');const r=build('occupied');assert.notEqual(r.result[0],0);assert.equal(readFileSync(path,'utf8'),'preserve');assert.equal(existsSync(r.target),false);
});
test('overflowing time scales are rejected before duration multiplication', {skip:!available},()=>{
 const b=Buffer.from(readFileSync(source));
 b.writeUInt32BE(0xffffffff,at(b,'moov/mvhd').payload+12);
 b.writeUInt32BE(0xffffffff,at(b,'moov/trak/mdia/mdhd').payload+12);
 b.writeUInt32BE(0xffffffff,at(b,'moov/trak/mdia/minf/stbl/stts').payload+12);
 const src=join(dir,'overflow-times.mp4');writeFileSync(src,b);
 const r=build('overflow-result',86400000,src,1);assert.notEqual(r.result[0],0);assert.equal(existsSync(r.target),false);
});

const reader=b=>({length:b.length,readAt:(p,n)=>new Uint8Array(b.subarray(p,p+n))});
function packetRate(path,limit) {
 const rows=command('ffprobe',['-v','error','-select_streams','v:0','-show_entries','packet=size,duration_time','-of','csv=p=0',path])
  .trim().split('\n').slice(0,limit).map(line=>line.split(',').map(Number));
 // ffprobe 按 duration_time,size 输出。
 return rows.reduce((sum,row)=>sum+row[1]*8,0)/rows.reduce((sum,row)=>sum+row[0],0);
}
test('average bitrate counts one encoded cycle, ignores repeats and audio, and is omitted when unreadable', {skip:!available},()=>{
 const close=(a,b)=>assert(Math.abs(a-b)<=b*0.001,`${a} vs ${b}`);
 const one=averageVideoBitrate(reader(readFileSync(source)));
 close(one,packetRate(source,30));
 for(const duration of [2500,5000,60000]) {
  const {target}=build('rate-'+duration,duration);
  close(averageVideoBitrate(reader(readFileSync(target))),one);
 }
 const sound=join(dir,'sound.mp4');
 command('ffmpeg',['-v','error','-i',source,'-f','lavfi','-i','sine=d=1','-c:v','copy','-c:a','aac','-y',sound]);
 close(averageVideoBitrate(reader(readFileSync(sound))),one);
 const bytes=readFileSync(source);
 assert.equal(averageVideoBitrate(reader(bytes.subarray(0,bytes.length-40))),0);
 assert.equal(averageVideoBitrate(reader(Buffer.from('not a movie'))),0);
});
