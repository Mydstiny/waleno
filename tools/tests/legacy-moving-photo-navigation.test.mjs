import assert from 'node:assert/strict';
import vm from 'node:vm';
import test from 'node:test';
import { stripTypeScriptTypes } from 'node:module';
import { readEtsSource, methodBody } from './ets-source.mjs';
const source=readEtsSource(new URL('../../entry/src/main/ets/pages/MyWallpapersPage.ets',import.meta.url));
const signatures=['private onCellClick(item: LocalWallpaper): void {','private cancelPreviewPreparation(): void {','private async prepareCellAndOpen(item: LocalWallpaper): Promise<void> {'];
const body=stripTypeScriptTypes(`class Page {${signatures.map(x=>methodBody(source,x)).join('\n')}} new Page();`);
const settle=()=>new Promise(setImmediate);
function fixture(){
  const pending=[],opened=[],notices=[],selected=[];
  const page=vm.runInNewContext(body,{WallpaperType:{IMAGE:'image'},prepareWallpaperForPreview:(id,cancelled)=>new Promise((resolve,reject)=>pending.push({id,cancelled,resolve,reject}))});
  Object.assign(page,{isActive:true,appInBackground:false,tabVisible:true,selectionMode:false,showDetailSheet:false,preparingLocalId:0,previewPreparationSequence:0,
    openPreparedCell:x=>opened.push(x),openNotice:(...x)=>notices.push(x),toggleSelection:x=>selected.push(x)});
  return {page,pending,opened,notices,selected};
}
const image={id:1,wallpaperType:'image',filePath:'/owned.jpg'},video={id:1,wallpaperType:'video',filePath:'/owned.moving.mp4'};
test('duplicate taps start one preparation and navigate using the updated record',async()=>{
  const f=fixture();f.page.onCellClick(image);f.page.onCellClick(image);assert.equal(f.pending.length,1);assert.equal(f.page.preparingLocalId,1);
  f.pending[0].resolve(video);await settle();assert.deepEqual(f.opened,[video]);assert.equal(f.page.preparingLocalId,0);
});
test('tab/background/selection/detail changes suppress late navigation and error dialogs',async()=>{
  for(const change of [{tabVisible:false},{appInBackground:true},{selectionMode:true},{showDetailSheet:true}]){
    const f=fixture();f.page.onCellClick(image);Object.assign(f.page,change);assert.equal(f.pending[0].cancelled(),true);
    f.pending[0].reject(new Error('cancelled'));await settle();assert.equal(f.opened.length,0);assert.equal(f.notices.length,0);assert.equal(f.page.preparingLocalId,0);
  }
});
test('a stale result cannot clear a newer preparation',async()=>{
  const f=fixture();f.page.onCellClick(image);f.page.cancelPreviewPreparation();f.page.onCellClick({...image,id:2});
  f.pending[0].resolve(video);await settle();assert.equal(f.page.preparingLocalId,2);assert.equal(f.opened.length,0);
  f.pending[1].resolve({...video,id:2});await settle();assert.equal(f.opened.length,1);assert.equal(f.opened[0].id,2);
});
test('an active failure resets progress and permits another attempt',async()=>{
  const f=fixture();f.page.onCellClick(image);f.pending[0].reject(new Error('not enough space'));await settle();
  assert.equal(f.notices.length,1);assert.equal(f.page.preparingLocalId,0);f.page.onCellClick(image);assert.equal(f.pending.length,2);
  f.pending[1].resolve(image);await settle();assert.deepEqual(f.opened,[image]);
});
test('existing videos and multi-selection keep their direct behavior',()=>{
  const f=fixture();f.page.onCellClick(video);assert.deepEqual(f.opened,[video]);assert.equal(f.pending.length,0);
  f.page.selectionMode=true;f.page.onCellClick(image);assert.deepEqual(f.selected,[image]);assert.equal(f.pending.length,0);
});
