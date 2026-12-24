import assert from 'node:assert/strict';
import { stripTypeScriptTypes } from 'node:module';
import { runInNewContext } from 'node:vm';
import test from 'node:test';
import { methodBody, readEtsSource } from './ets-source.mjs';
const source=readEtsSource(new URL('../../entry/src/main/ets/pages/MotionWallpaperPage.ets',import.meta.url));
function setup() {
  const events={writes:0,opens:[],pending:null,openFails:false};
  const body=['private async saveGallery(): Promise<void> {','private async openSavedGallery(): Promise<void> {'].map(s=>methodBody(source,s)).join('\n');
  const page=runInNewContext(stripTypeScriptTypes(`class Page { ${body} }new Page();`),{
    saveMediaFile:async()=>{ events.writes++;return events.pending ? await events.pending : {ok:true,uri:'file://media/Photo/42/new.jpg'}; },
    openGallery:async(_ctx,uri)=>{events.opens.push(uri);if(events.openFails)throw Error('unavailable');return true;},
    removeSingleFileMovingPhoto:()=>{},removeWorkFile:()=>{},recordMediaHandoff:()=>{},TARGET_BOTH:2,
    saveMovingPhoto:async()=>{ events.writes++;return await events.pending; },
  });
  Object.assign(page,{active:true,appInBackground:false,saving:false,stage:'ready',outputPath:'/own/out.jpg',
    clipPath:'/own/clip.mp4',pairedOutput:false,sourceName:'owned',generation:1,savedAssetUri:'',
    blocked(){return this.saving;},ctx:()=>({})});
  return {page,events};
}
test('saved result reopens the exact asset and repeated save callbacks cannot create duplicates',async()=>{
 const {page,events}=setup();await page.saveGallery();await page.saveGallery();await page.openSavedGallery();
 assert.equal(events.writes,1);assert.equal(page.stage,'saved');assert.equal(page.savedAssetUri,'file://media/Photo/42/new.jpg');
 assert.deepEqual(events.opens,Array(3).fill('file://media/Photo/42/new.jpg'));
});
test('failed Gallery launch retains the saved URI for retry without saving another asset',async()=>{
 const {page,events}=setup();events.openFails=true;await page.saveGallery();
 assert.equal(page.stage,'saved');assert(page.savedAssetUri);events.openFails=false;await page.openSavedGallery();
 assert.equal(events.writes,1);assert.equal(events.opens.length,2);
});
test('background completion defers Gallery launch, and busy callbacks cannot overlap saves',async()=>{
 const {page,events}=setup();let resolve;events.pending=new Promise(r=>resolve=r);
 const saving=page.saveGallery();await page.saveGallery();assert.equal(events.writes,1);
 page.appInBackground=true;resolve({ok:true,uri:'file://media/Photo/43/new.jpg'});await saving;
 assert.equal(events.opens.length,0);assert.equal(page.savedAssetUri,'file://media/Photo/43/new.jpg');
 page.appInBackground=false;await page.openSavedGallery();assert.equal(events.opens.length,1);
});
test('a stale generation or closed page cannot attach a saved URI to another conversion',async()=>{
 for(const state of ['generation','closed']) {
  const {page,events}=setup();let resolve;events.pending=new Promise(r=>resolve=r);const saving=page.saveGallery();
  if(state==='generation')page.generation++;else page.active=false;
  resolve({ok:true,uri:'file://media/Photo/44/new.jpg'});await saving;
  assert.equal(events.opens.length,0);assert.equal(page.savedAssetUri,'');
 }
});

test('receipt recognition remains independent from saving and opening', async () => {
  // 单文件由图库稍后拆出动态部分，保存当下读到“静态”不能当成没有识别；配对保存的结果是确定的。
  for (const [paired,check,motion,expected] of [[false,false,false,'unknown'],[false,true,false,'unknown'],[false,true,true,'motion'],
    [true,true,false,'still'],[true,true,true,'motion']]) {
    const {page,events}=setup();page.pairedOutput=paired;
    events.pending=Promise.resolve({ok:true,uri:'owned',verifyChecked:check,verifiedMovingPhoto:motion});
    await page.saveGallery();
    await page.saveGallery();
    assert.equal(page.recognition,expected);
    assert.equal(events.writes,1);
  }
});

test('committed asset without usable URI cannot be written again by a duplicate callback',async()=>{
 const {page,events}=setup();
 events.pending=Promise.resolve({ok:true,uri:'',verifyChecked:false});
 await page.saveGallery();await page.saveGallery();
 assert.equal(events.writes,1);
 assert.equal(events.opens.length,0);
 assert.equal(page.stage,'saved');
 assert.match(page.statusText,/核对/);
});

test('the guide names the only setup that keeps the home screen moving', () => {
  assert.doesNotMatch(source, /loopAll|LOOP_TOTAL_MS/);
  assert.match(source, /点亮左下角的“动态”/);
  assert.match(source, /锁屏和桌面都要勾选/);
  assert.match(source, /锁屏再解锁一次/);
  assert.doesNotMatch(source, /仅桌面|只选择桌面/);
});
