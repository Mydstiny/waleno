import assert from 'node:assert/strict';
import test from 'node:test';
import { stripTypeScriptTypes } from 'node:module';
import { runInNewContext } from 'node:vm';
import { methodBody, readEtsSource } from './ets-source.mjs';

const service=readEtsSource(new URL('../../entry/src/main/ets/services/MovingPhotoService.ets',import.meta.url));
const pageSource=readEtsSource(new URL('../../entry/src/main/ets/pages/MotionWallpaperPage.ets',import.meta.url));
test('the real service passes prediction only to silent60fps native export and preserves native feedback',async()=>{
 const result={ok:true,interpolatedFrames:51,interpolationFallback:''};const calls=[];
 const body=service.slice(service.indexOf('export function exportMovingClip('),service.indexOf('export function cancelMovingClip(')).replace(/^export /,'');
 const fn=runInNewContext(stripTypeScriptTypes(body+'\nexportMovingClip;'),{movingnapi:{exportClip:o=>{calls.push(o);return Promise.resolve(result);}}});
 const layout={srcX:1,srcY:2,srcW:2560,srcH:1600,outW:2560,outH:1600,dstX:0,dstY:0,dstW:2560,dstH:1600};
 for(const [requested,fps,audio,budget,expected] of [[true,60,false,0,true],[false,60,false,0,false],
  [true,30,false,0,false],[true,60,true,0,false],[true,0,false,2,false],[true,60,false,2,false]]) {
  const r=await fn('/own/source.mp4','/own/result.mp4',0,2000,layout,audio,0,fps,5100,budget,0,300,requested);
  assert.equal(r,result);const o=calls.at(-1);assert.equal(o.motionInterpolation,expected);
  assert.equal(o.totalDurationMs,5100);assert.equal(o.crossfadeMs,300);assert.equal(o.outW,2560);
 }
});

test('changing output modes clears hidden interpolation and changing the switch invalidates old output',()=>{
 const signatures=['private setMotionInterpolation(on: boolean): void {','private setQuality(quality: MotionQuality): void {',
  'private setKeepAudio(on: boolean): void {','private invalidateOutput(): void {','private clearOutput(): void {'];
 const bodies=signatures.map(s=>methodBody(pageSource,s));const removed=[];
 const page=runInNewContext(stripTypeScriptTypes(`class Page{${bodies.join('\n')}}new Page();`),{
  removeSingleFileMovingPhoto:p=>{if(p)removed.push(p);},removeWorkFile:(_ctx,p)=>{if(p)removed.push(p);}});
 Object.assign(page,{advancedMotion:true,sourceKind:'video',quality:'smooth60',stage:'ready',motionInterpolation:false,
  outputPath:'/own/old.jpg',clipPath:'/own/old.mp4',coverPath:'',outputInterpolationSummary:'old feedback',
  seamGeneration:0,startMs:0,coverOffsetMs:0,blocked:()=>false,audioRoute:()=>false,ctx:()=>({}),
  syncPlayLength:()=>{},seekPreview:()=>{},maxStartMs:()=>0,clipLengthMs:()=>1000});
 page.setMotionInterpolation(true);assert.equal(page.motionInterpolation,true);
 assert.equal(page.outputInterpolationSummary,'');assert.equal(page.stage,'edit');assert.deepEqual(removed,['/own/old.jpg','/own/old.mp4']);
 page.setQuality('smooth30');assert.equal(page.motionInterpolation,false);
 page.setMotionInterpolation(true);assert.equal(page.motionInterpolation,false);
 page.quality='smooth60';page.setMotionInterpolation(true);page.setKeepAudio(true);assert.equal(page.motionInterpolation,false);
 page.motionInterpolation=true;page.blocked=()=>true;page.setMotionInterpolation(false);assert.equal(page.motionInterpolation,true,'busy conversion settings are immutable');
});
