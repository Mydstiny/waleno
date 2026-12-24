import assert from 'node:assert/strict';
import test from 'node:test';
import { readFileSync } from 'node:fs';
import { stripTypeScriptTypes } from 'node:module';
import { runInNewContext } from 'node:vm';
import { loadEtsModule } from './ets-module.mjs';
import { methodBody, readEtsSource } from './ets-source.mjs';

const base=new URL('../../entry/src/main/ets/',import.meta.url);
const resolver=await loadEtsModule(new URL('services/WallpaperProjectResolver.ets',base).pathname);
const store=readFileSync(new URL('services/LocalWallpaperStore.ets',base),'utf8');
function topFunction(source,signature){
 const start=source.indexOf(signature),end=source.indexOf('\n}\n',start);assert(start>=0&&end>start);
 return source.slice(start,end+2).replace(/^export /,'');
}
test('actual local classification and private-copy suffixes accept MOV/M4V without admitting unknown files',()=>{
 const code=['export function isMpkgFileName(','export function classifyLocalWallpaperFile(',
  'export function projectKindToWallpaperType(','function getSafeExtension('].map(s=>topFunction(store,s)).join('\n');
 const types={VIDEO:'video',IMAGE:'image',WEB:'web',SCENE:'scene',UNKNOWN:'unknown'};
 const api=runInNewContext(stripTypeScriptTypes(code+'\n({classifyLocalWallpaperFile,getSafeExtension});'),{
  inspectMediaKind:resolver.inspectMediaKind,WallpaperType:types});
 for(const [name,suffix] of [['Clip.MOV','.mov'],['Clip.m4v','.m4v']]){
  assert.equal(api.classifyLocalWallpaperFile(name),types.VIDEO);
  assert.equal(api.getSafeExtension(name),suffix,'private copy retains a decoder-usable container suffix');
 }
 for(const name of ['movie.mov.exe','video.m3u8','document.txt']){
  assert.equal(api.classifyLocalWallpaperFile(name),null);assert.equal(api.getSafeExtension(name),'.bin');
 }
});

test('the legacy editor sends MOV/M4V to the real metadata step instead of classifying them as still images',()=>{
 const src=readEtsSource(new URL('pages/MovingPhotoEditorPage.ets',base));const calls=[];
 const page=runInNewContext(stripTypeScriptTypes(`class Page{${methodBody(src,'private loadSource(path: string, name: string, startMs: number): void {')}}new Page();`),{
  FRAMING_FILL:'fill',PHASE_EDIT:'edit',probeVideoInfo:path=>{calls.push(path);return new Promise(()=>{});}});
 Object.assign(page,{loadSequence:0,resetSingleFile:()=>{},releaseThumbs:()=>{},releaseCoverFrame:()=>{}});
 for(const name of ['Clip.MOV','Clip.m4v']){
  const path='/own/'+name;page.loadSource(path,name,0);assert.equal(page.sourceUnsupported,'');
  assert.equal(page.sourceName,'Clip');assert.equal(calls.at(-1),path);
 }
 page.loadSource('/own/still.png','still.png',0);assert.equal(calls.length,2);assert.match(page.sourceUnsupported,/静态/);
});
