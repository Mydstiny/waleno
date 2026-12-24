import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { stripTypeScriptTypes } from 'node:module';
import vm from 'node:vm';
import test from 'node:test';
import { methodBody } from './ets-source.mjs';
const source=readFileSync(new URL('../../entry/src/main/ets/pages/MyWallpapersPage.ets',import.meta.url),'utf8');
function fixture() {
  let resolve;const delayed=new Promise(r=>{resolve=r;});const storage=new Map(),notices=[];
  const methods=['private cancelPreviewPreparation(): void {','private activeShareIds(): number[] {','private onDetailVisibilityChange(): void {','private selectFromDetails(): void {','private openDetails(item: LocalWallpaper): void {'].map(s=>methodBody(source,s)).join('\n');
  const page=vm.runInNewContext(stripTypeScriptTypes(`class Page { ${methods} }\nnew Page()`),{SHARE_MAX_ITEMS:20,WallpaperType:{VIDEO:'video'},probeVideoInfo:()=>delayed,AppStorage:{setOrCreate:(k,v)=>storage.set(k,v)}});
  Object.assign(page,{isActive:true,appInBackground:false,isImporting:false,isRemoving:false,sharePreparing:false,selectionMode:false,selectedIds:[],showDetailSheet:false,detailItem:null,detailSequence:0,preparingLocalId:0,previewPreparationSequence:0,shareBridge:{refresh(){}},openNotice:(...v)=>notices.push(v),tr:v=>v});
  return {page,storage,notices,resolve};
}
test('detail share uses only focused item and restores an existing multi-selection after closing',()=>{
  const {page}=fixture();page.selectionMode=true;page.selectedIds=[1,2];page.detailItem={id:9};page.showDetailSheet=true;
  assert.equal(page.activeShareIds().join(','),'9');assert.equal(page.selectedIds.join(','),'1,2');
  page.showDetailSheet=false;page.onDetailVisibilityChange();assert.equal(page.activeShareIds().join(','),'1,2');
});
test('multi-select preselects focused item once, preserves existing choices and respects busy/size guards',()=>{
  const {page,storage,notices}=fixture();page.detailItem={id:3};page.showDetailSheet=true;page.selectFromDetails();
  assert.equal(page.selectedIds.join(','),'3');assert.equal(page.selectionMode,true);assert.equal(page.showDetailSheet,false);assert.equal(storage.get('wallpaperSelectionActive'),true);
  page.showDetailSheet=true;page.selectFromDetails();assert.equal(page.selectedIds.join(','),'3');
  page.selectedIds=Array.from({length:20},(_,i)=>i);page.detailItem={id:99};page.selectFromDetails();assert.equal(page.selectedIds.length,20);assert.equal(notices.length,1);
  page.selectedIds=[1];page.sharePreparing=true;page.selectFromDetails();assert.equal(page.selectedIds.join(','),'1');
});
test('late video metadata cannot populate an image opened immediately afterwards or a dismissed detail',async()=>{
  const {page,resolve}=fixture();page.openDetails({id:1,wallpaperType:'video',filePath:'/own/video.mp4'});
  page.openDetails({id:2,wallpaperType:'image'});resolve({width:1920,height:1080,durationMs:1000,hasAudio:false});await Promise.resolve();
  assert.equal(page.detailItem.id,2);assert.equal(page.detailVideoInfo,'');
  const f=fixture();f.page.openDetails({id:1,wallpaperType:'video',filePath:'/own/video.mp4'});f.page.showDetailSheet=false;f.page.onDetailVisibilityChange();f.resolve({width:64,height:64,durationMs:1000});await Promise.resolve();assert.equal(f.page.detailVideoInfo,'');
});

function deleteFixture(results) {
  const methods=['private requestDeleteFromDetails(): void {','private openPendingDetailDelete(): void {','private requestDeleteSelected(): void {','private async deleteSelectedItems(): Promise<void> {','private cancelSelection(): void {'].map(s=>methodBody(source,s)).join('\n');
  const deleted=[],notices=[],storage=new Map();let loads=0;
  const page=vm.runInNewContext(stripTypeScriptTypes(`class Page { ${methods} }\nnew Page()`),{
    deleteWallpaper:async id=>{deleted.push(id);if(results[id]==='throw'){throw new Error('x');}return results[id]!==false;},
    hilog:{warn(){}},DOMAIN:0,TAG:'t',DETAIL_DELETE_CONFIRM_DELAY_MS:360,setTimeout:()=>0,AppStorage:{setOrCreate:(k,v)=>storage.set(k,v)}});
  Object.assign(page,{isActive:false,appInBackground:false,isImporting:false,isRemoving:false,sharePreparing:false,selectionMode:true,selectedIds:[],
    showDetailSheet:false,showDeleteSheet:false,detailItem:null,deleteTarget:null,deleteIds:[],pendingDetailDelete:false,operationSequence:0,
    isCurrentOperation(seq){return seq===this.operationSequence;},loadItems(){loads++;},openNotice:(...v)=>notices.push(v),shareBridge:{refresh(){}}});
  return {page,deleted,notices,loads:()=>loads};
}
test('detail sheet delete closes details first and confirms the focused wallpaper only',()=>{
  const {page}=deleteFixture({});page.detailItem={id:7,fileName:'a.jpg'};page.showDetailSheet=true;page.deleteIds=[1,2];
  page.requestDeleteFromDetails();
  assert.equal(page.showDetailSheet,false);assert.equal(page.pendingDetailDelete,true);assert.equal(page.deleteTarget.id,7);assert.equal(page.deleteIds.length,0);
  assert.equal(page.showDeleteSheet,false);
  const busy=deleteFixture({});busy.page.detailItem={id:7};busy.page.isRemoving=true;busy.page.showDetailSheet=true;busy.page.requestDeleteFromDetails();
  assert.equal(busy.page.showDetailSheet,true);assert.equal(busy.page.pendingDetailDelete,false);
  // onDisappear 与定时兜底都走 openPendingDetailDelete，只打开一次。
  page.isActive=true;page.openPendingDetailDelete();assert.equal(page.showDeleteSheet,true);assert.equal(page.pendingDetailDelete,false);
  page.showDeleteSheet=false;page.openPendingDetailDelete();assert.equal(page.showDeleteSheet,false);
  assert.match(source,/onDisappear: \(\): void => \{\s*this\.showDetailSheet = false;\s*this\.openPendingDetailDelete\(\);/);
  assert.match(source,/setTimeout\(\(\): void => \{\s*this\.openPendingDetailDelete\(\);\s*\}, DETAIL_DELETE_CONFIRM_DELAY_MS\);/);
  assert.match(source,/SymbolGlyph\(\$r\('sys\.symbol\.trash'\)\)[\s\S]{0,200}\.id\('wallpaper_detail_delete'\)/);
});
test('multi-select delete confirms the selected ids, deletes each, reports failures and leaves selection',async()=>{
  const {page,deleted,notices,loads}=deleteFixture({2:false,3:'throw'});page.selectedIds=[1,2,3];page.deleteTarget={id:9};
  page.requestDeleteSelected();
  assert.equal(page.showDeleteSheet,true);assert.equal(page.deleteTarget,null);assert.equal(page.deleteIds.join(','),'1,2,3');
  page.selectedIds.push(4);assert.equal(page.deleteIds.join(','),'1,2,3');
  await page.deleteSelectedItems();
  assert.equal(deleted.join(','),'1,2,3');assert.equal(page.selectionMode,false);assert.equal(page.selectedIds.length,0);
  assert.equal(page.isRemoving,false);assert.equal(loads(),1);assert.equal(notices.length,1);assert.match(notices[0][1],/^2 张壁纸未能删除/);
  const empty=deleteFixture({});empty.page.requestDeleteSelected();assert.equal(empty.page.showDeleteSheet,false);
  assert.match(source,/Button\(this\.tr\('删除'\)\)\.id\('wallpaperSelectionDelete'\)/);
  assert.match(source,/if \(this\.deleteIds\.length > 0\) \{\s*this\.deleteSelectedItems\(\);\s*\} else \{\s*this\.deleteCurrentItem\(\);/);
});
