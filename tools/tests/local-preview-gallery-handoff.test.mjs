import assert from 'node:assert/strict';
import test from 'node:test';
import { stripTypeScriptTypes } from 'node:module';
import { runInNewContext } from 'node:vm';
import { methodBody, readEtsSource } from './ets-source.mjs';

const source=readEtsSource(new URL('../../entry/src/main/ets/pages/LocalWallpaperPreviewPage.ets',import.meta.url));
const service=readEtsSource(new URL('../../entry/src/main/ets/services/MovingPhotoService.ets',import.meta.url));
const actualService=runInNewContext(stripTypeScriptTypes(service.replace(/^import .*;\n/gm,'').replace(/^export /gm,'')+
 ';({imageGalleryMime,openGalleryImage});'));
function setup(){
 const writes=[],opens=[],imageOpens=[];let finishOpen;
 const methods=['private exportVideoToAlbum(): void {','private openNotice(title: string, message: string): void {',
  'private async openSavedGallery(): Promise<void> {'].map(s=>methodBody(source,s)).join('\n');
 const context={filesDir:'/own/files'};
 const page=runInNewContext(stripTypeScriptTypes(`class Page{${methods}}new Page();`),{
  getContext:()=>context,motionConversionText:t=>t,
  saveMediaFile:(...args)=>new Promise(resolve=>writes.push({args,resolve})),
  imageGalleryMime:actualService.imageGalleryMime,
  openGallery:(_ctx,uri)=>{opens.push(uri);return new Promise(resolve=>{finishOpen=resolve;});},
  openGalleryImage:(_ctx,uri,mime)=>{imageOpens.push({uri,mime});return new Promise(resolve=>{finishOpen=resolve;});}
 });
 Object.assign(page,{isActive:true,appInBackground:false,isVideo:true,filePath:'/own/video.mp4',
  originalPhotoPath:'/own/complete.jpg',mediaError:'',isApplying:false,isExportingMedia:false,
  operationSequence:1,noticeGalleryUri:'',noticeGalleryMime:'',showNoticeSheet:false,appLanguage:'zh',displayTitle:()=> 'Owned JPG'});
 return {page,writes,opens,imageOpens,context,finishOpen:v=>finishOpen(v)};
}
const tick=()=>new Promise(setImmediate);
test('saving a complete moving JPG preserves the original and exposes only its exact successful receipt',async()=>{
 const h=setup();h.page.exportVideoToAlbum();h.page.exportVideoToAlbum();assert.equal(h.writes.length,1);
 assert.deepEqual(h.writes[0].args,[h.context,'/own/complete.jpg','Owned JPG',false]);
 const uri='file://media/Photo/42/owned/owned.jpg';h.writes[0].resolve({ok:true,uri});await tick();
 assert.equal(h.page.noticeGalleryUri,uri);assert.equal(h.page.showNoticeSheet,true);assert.equal(h.opens.length,0);
 const opening=h.page.openSavedGallery();await h.page.openSavedGallery();assert.deepEqual(h.opens,[uri]);
 assert.equal(h.page.noticeGalleryUri,'');h.finishOpen(true);await opening;
 assert.equal(h.writes.length,1,'opening the saved photo does not create another asset');
});
test('ordinary video, bad receipts and failed writes never expose a moving-photo Gallery action',async()=>{
 for(const [original,result] of [['',{ok:true,uri:'file://media/Photo/42/x.jpg'}],
  ['/own/complete.jpg',{ok:true,uri:'file://other/42/x.jpg'}],
  ['/own/complete.jpg',{ok:false,errorCode:201}],['/own/complete.jpg',{ok:true}]]){
  const h=setup();h.page.originalPhotoPath=original;h.page.noticeGalleryUri='old';h.page.exportVideoToAlbum();
  assert.equal(h.page.noticeGalleryUri,'');h.writes[0].resolve(result);await tick();
  assert.equal(h.page.noticeGalleryUri,'');await h.page.openSavedGallery();assert.equal(h.opens.length,0);
 }
});
test('ordinary images retain an exact receipt and their container MIME without resaving or using the moving-photo handoff',async()=>{
 for(const [path,mime] of [['/own/control.png','image/png'],['/own/loop.AVIF','image/avif'],['/own/once.avis','image/avif'],['/own/control.webp','image/webp'],['/own/frames.heifs','image/heif-sequence']]){
  const h=setup();Object.assign(h.page,{originalPhotoPath:'',isVideo:false,filePath:path});h.page.exportVideoToAlbum();
  assert.equal(h.writes.length,1);assert.deepEqual(h.writes[0].args,[h.context,path,'Owned JPG',false]);
  const uri='file://media/Photo/42/owned/'+path.split('/').at(-1);h.writes[0].resolve({ok:true,uri});await tick();
  assert.equal(h.page.noticeGalleryUri,uri);assert.equal(h.page.noticeGalleryMime,mime);
  const opening=h.page.openSavedGallery();await h.page.openSavedGallery();
  assert.deepEqual(h.imageOpens,[{uri,mime}]);assert.deepEqual(h.opens,[]);
  assert.equal(h.page.noticeGalleryMime,'');h.finishOpen(true);await opening;assert.equal(h.writes.length,1);
 }
});
test('ordinary image handoff sends only the exact saved URI and a recognized image MIME',async()=>{
 const wants=[];const ctx={startAbility:async want=>wants.push(want)};
 const uri='file://media/Photo/42/owned/loop.avif';assert.equal(await actualService.openGalleryImage(ctx,uri,'image/avif'),true);
 assert.equal(wants.length,1);assert.equal(wants[0].uri,uri);assert.equal(wants[0].type,'image/avif');
 assert.equal(wants[0].bundleName,'com.huawei.hmos.photos');assert.equal(wants[0].action,'ohos.want.action.viewData');
 for(const [badUri,mime] of [['file://other/42/a.avif','image/avif'],[uri+'?other=1','image/avif'],[uri,'text/html'],[uri,'image/movingPhoto']]){
  assert.equal(await actualService.openGalleryImage(ctx,badUri,mime),false);
 }
 assert.equal(wants.length,1,'invalid receipts/types do not launch another target');
});
test('failed exact-image handoff never opens Gallery home and MIME detection never substitutes JPEG for an unsupported container',async()=>{
 const wants=[];const ctx={startAbility:async want=>{wants.push(want);throw Error('not available');}};
 assert.equal(await actualService.openGalleryImage(ctx,'file://media/Photo/42/a.avif','image/avif'),false);
 assert.equal(wants.length,1);assert.equal(wants[0].type,'image/avif');
 for(const file of ['unknown.bin','not-an-image','page.html','video.mp4'])assert.equal(actualService.imageGalleryMime(file),'');
 assert.equal(actualService.imageGalleryMime('/own/control.heif'),'image/heif');
 assert.equal(actualService.imageGalleryMime('/own/control.heics'),'image/heic-sequence');
});
test('stale save completion cannot attach a URI after leaving or starting another operation',async()=>{
 for(const state of ['inactive','sequence']){
  const h=setup();h.page.exportVideoToAlbum();if(state==='inactive')h.page.isActive=false;else h.page.operationSequence++;
  h.writes[0].resolve({ok:true,uri:'file://media/Photo/42/x.jpg'});await tick();
  assert.equal(h.page.noticeGalleryUri,'');assert.equal(h.page.showNoticeSheet,false);
 }
});
test('explicit Gallery handoff respects background and preserves a newer notice on late failure',async()=>{
 const h=setup();h.page.noticeGalleryUri='file://media/Photo/42/x.jpg';h.page.showNoticeSheet=true;
 h.page.appInBackground=true;await h.page.openSavedGallery();assert.equal(h.opens.length,0);
 h.page.appInBackground=false;const opening=h.page.openSavedGallery();h.page.openNotice('New status','Owned operation');
 h.finishOpen(false);await opening;assert.equal(h.page.noticeTitle,'New status');assert.equal(h.page.noticeGalleryUri,'');
 const j=setup();j.page.noticeGalleryUri='file://media/Photo/43/x.jpg';j.page.showNoticeSheet=true;
 const second=j.page.openSavedGallery();j.finishOpen(false);await second;
 assert.equal(j.page.showNoticeSheet,true);assert.match(j.page.noticeMessage,/已保存/);assert.equal(j.writes.length,0);
});
