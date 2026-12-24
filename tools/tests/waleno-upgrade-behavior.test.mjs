import assert from 'node:assert/strict';
import {readFileSync} from 'node:fs';
import {runInNewContext} from 'node:vm';
import {stripTypeScriptTypes} from 'node:module';
import test from 'node:test';
import {methodBody} from './ets-source.mjs';

function page(file,methods,globals) {
  const source=readFileSync(new URL('../../entry/src/main/ets/pages/'+file+'.ets',import.meta.url),'utf8');
  const body=methods.map(key=>methodBody(source,'private '+key+'(')).join('\n');
  return runInNewContext(stripTypeScriptTypes('class Page {'+body+'} new Page()'),globals);
}

test('a late response during debounce cannot repaint a list or cache an obsolete result',async()=>{
  for (let i=0;i<20;i++) {
    const reply=Promise.withResolvers();
    const snapshot=Promise.withResolvers();
    let writes=0;
    const p=page('SearchPage',['async doSearch','async showSnapshotWhileLoading','onSearchTextChanged','applySearchResult'],{
      readWorkshopBrowseCache:()=>snapshot.promise,ApiClient:{searchDirect:()=>reply.promise},
      isNetworkAvailable:()=>true,isWorkshopLinkInput:()=>false,DEBOUNCE_MS:500,
      SearchState:{LOADING:1,RESULT:2},FooterState:{NONE:0},saveWorkshopBrowseCacheSync(){writes++},
      clearTimeout(){},setTimeout(fn,ms){assert.equal(ms,500);return 9}
    });
    Object.assign(p,{isActive:true,appInBackground:false,debounceTimer:-1,searchText:'A',requestSequence:0,
      currentSort:()=>({steam:0}),currentTags:()=>[],currentCacheKey(){return this.searchText},revealItems(){}});
    const pending=p.doSearch();
    p.searchText=i%2?'B':'';
    p.onSearchTextChanged(p.searchText);
    reply.resolve({items:[{workshopId:'1'}],nextCursor:'previous'});
    snapshot.resolve({items:[{workshopId:'2'}],nextCursor:''});
    await pending;
    assert.equal(p.items.length,0);
    assert.equal(p.nextCursor,'');
    assert.equal(writes,0);
  }
});

test('filter by temporal metadata and reuse a sorted result until an input changes',async()=>{
  const kinds={All:0,Image:1,Animated:2,Video:3,Other:4,Pending:5,Computer:6,Original:7};
  const p=page('MyWallpapersPage',['async classifyImages','visibleItems','matchesTypeFilter','isAnimatedImage'],{
    LocalTypeFilter:kinds,LocalSortMode:{Name:1,Size:2},WallpaperType:{IMAGE:1,VIDEO:2},
    readAnimatedInfo:async file=>({frameCount:file==='a.png'?3:file==='depth.heic'?2:file==='missing'?0:1,
      delays:file==='a.png'?[50,60,100]:[]})});
  const items=['a.png','b.webp','c.avif','d.heic','depth.heic','missing'].map((name,id)=>({
    id,filePath:name,fileName:name,wallpaperType:1,tags:'',lastAccessedAt:id,importedAt:id}));
  Object.assign(p,{isActive:true,loadSequence:1,appInBackground:false,items,searchText:'',sortMode:1,typeFilter:kinds.Image});
  await p.classifyImages(items,1);
  assert.equal(p.visibleItems().map(x=>x.id).join(','),'1,2,3');
  assert.equal(p.visibleItems(),p.visibleItems());
  p.typeFilter=kinds.Animated;
  assert.equal(p.visibleItems()[0].id,0);
  p.typeFilter=kinds.Pending;
  assert.equal(p.visibleItems().length,2);
  p.searchText='depth';
  assert.equal(p.visibleItems().length,1);
});

for (const file of ['FavoritesPage','SubscriptionsPage']) {
  test(file+' metadata retry respects owner and first-page cache',async()=>{
    for(const change of ['none','account','later','background']){
      let writes=0;
      const reply=Promise.withResolvers();
      const p=page(file,['missingItem','async retryMissingItem'],{
        resolveLibraryItems:()=>reply.promise,saveSteamLibraryCacheSync:()=>writes++});
      Object.assign(p,{isActive:true,isLoading:false,loadSequence:5,steamId:'fixture',retrySequence:0,
        items:[{title:'Workshop 壁纸 7',workshopId:'7',previewUrl:'',author:''}],laterWindow:change==='later'});
      const run=p.retryMissingItem();
      if(change==='account')p.steamId='other';
      if(change==='background')p.appInBackground=true;
      reply.resolve([{title:'resolved',workshopId:'7',previewUrl:'owned',author:''}]);
      await run;
      assert.equal(writes,Number(change==='none'));
      assert.equal(p.items[0].title==='resolved',change==='none'||change==='later');
    }
  });
}

test('100, 1000 and 5000 row libraries reuse one ordering and invalidate on metadata and replacement',()=>{
  for(const n of [100,1000,5000]){
    const p=page('MyWallpapersPage',['visibleItems','matchesTypeFilter','isAnimatedImage'],{
      LocalTypeFilter:{All:0,Image:1,Animated:2,Pending:5},LocalSortMode:{Name:1,Size:2},WallpaperType:{IMAGE:1}});
    const items=Array.from({length:n},(_,id)=>({id,fileName:'row'+id,tags:'',wallpaperType:1,
      fileSizeBytes:id%10,lastAccessedAt:id,importedAt:id}));
    Object.assign(p,{items,searchText:'',sortMode:0,typeFilter:0,imageKinds:{}});
    const list=p.visibleItems();
    assert.equal(list.length,n);
    assert.equal(list[0].id,n-1);
    for(let i=0;i<10;i++)assert.equal(p.visibleItems(),list);
    p.typeFilter=1;
    assert.equal(p.visibleItems().length,0);
    p.imageKinds={'1':'still'};
    assert.equal(p.visibleItems().length,1);
    p.items=items.slice(2);
    assert.equal(p.visibleItems().length,0);
    p.typeFilter=0;p.sortMode=2;
    assert.equal(p.visibleItems()[0].fileSizeBytes,9);
  }
});

test('duplicate suggestions compare the complete original and never unlink files', async()=>{
  const notices=[];
  const p=page('MyWallpapersPage',['async findCopies','compareSource'],{
    WallpaperType:{IMAGE:1,VIDEO:2},fileIo:{statSync:()=>({size:50})},
    hash:{hash:async path=>path==='different'?'b':'a'}});
  const rows=['original','copy','different'].map((path,id)=>({fileName:'item'+id,filePath:'shared-cover',
    sourcePackagePath:path,id,wallpaperType:1}));
  Object.assign(p,{detailSequence:2,isActive:true,appInBackground:false,detailItem:rows[0],showDetailSheet:true,
    items:rows,tr:x=>x,openNotice:(_,text)=>notices.push(text)});
  await p.findCopies();
  assert.deepEqual(notices,['item1']);
  assert.equal(rows.length,3);
});

function capabilityRuntime(){
  const source=name=>readFileSync(new URL('../../entry/src/main/ets/'+name+'.ets',import.meta.url),'utf8');
  const model=source('model/MotionCapability');
  const svc=source('services/MotionCapabilityService').replace(/import\s*\{[^}]+\}\s*from[^;]+;/g,'');
  const code=[model,svc,'({loadMotionCapability,runAutoMotionDetection,recordMotionObservation,recordManualMotionResult,motionCapabilitySnapshot,setMotionCapabilityForced,pendingMotionOnboarding})'].join('\n').replace(/^export /gm,'');
  const values=new Map(),deviceInfo={productModel:'fixture',deviceType:'tablet',displayVersion:'v1'};
  const disk={putSync:(k,v)=>values.set(k,v),getSync:(k,v)=>values.has(k)?values.get(k):v,flushSync(){}};
  const api=runInNewContext(stripTypeScriptTypes(code),{preferences:{getPreferencesSync:()=>disk},deviceInfo,
    AppStorage:{setOrCreate(){}},hilog:{info(){},warn(){}},APP_RELEASE_VERSION:'test'});
  api.loadMotionCapability({});
  return {api,deviceInfo,values,disk};
}

test('capabilities survive cold reads without treating gallery motion as desktop evidence',async()=>{
  const {api,deviceInfo}=capabilityRuntime();
  await api.runAutoMotionDetection({},'unknown');
  api.loadMotionCapability({});
  assert.equal(api.pendingMotionOnboarding(),'none');
  assert.equal(api.motionCapabilitySnapshot().access.advancedMotion,false);
  api.recordMotionObservation('gallery',true);
  const o=api.motionCapabilitySnapshot().observations;
  assert.deepEqual([o.gallery,o.lockScreen,o.desktop],['passed','unknown','unknown']);
  const older=api.runAutoMotionDetection({},'unsupported');
  await api.recordManualMotionResult({},true,'lockScreen',2,true);
  await older;
  await api.recordManualMotionResult({},false,'desktop',3,false);
  await api.runAutoMotionDetection({},'unsupported');
  api.loadMotionCapability({});
  const snapshot=api.motionCapabilitySnapshot();
  assert.equal(snapshot.record.source,'manual');
  assert.deepEqual([snapshot.observations.lockRepeated,snapshot.observations.desktop],[true,'failed']);
  deviceInfo.displayVersion='v2';
  api.loadMotionCapability({});
  assert.equal(api.motionCapabilitySnapshot().access.osChanged,true);
  assert.equal(api.motionCapabilitySnapshot().access.advancedMotion,false);
  await api.runAutoMotionDetection({});
  assert.equal(api.motionCapabilitySnapshot().record.movingPhotoPlayback,'unknown');
  assert.equal(api.motionCapabilitySnapshot().observations.lockScreen,'unknown');
});

test('new query fires once at 500ms, late old response cannot replace its result or cursor',async()=>{
  const a=Promise.withResolvers(),b=Promise.withResolvers(),calls=[],writes=[];
  let timer,ms;
  const p=page('SearchPage',['async doSearch','async showSnapshotWhileLoading','onSearchTextChanged','applySearchResult'],{
    readWorkshopBrowseCache:async()=>null,ApiClient:{searchDirect:q=>{calls.push(q);return q==='A'?a.promise:b.promise}},
    isNetworkAvailable:()=>true,isWorkshopLinkInput:()=>false,DEBOUNCE_MS:500,
    SearchState:{LOADING:1,RESULT:2},FooterState:{NONE:0},saveWorkshopBrowseCacheSync:k=>writes.push(k),
    clearTimeout(){},setTimeout(fn,delay){timer=fn;ms=delay;return 7}});
  Object.assign(p,{isActive:true,appInBackground:false,debounceTimer:-1,searchText:'A',requestSequence:0,
    currentSort:()=>({steam:0}),currentTags:()=>[],currentCacheKey(){return this.searchText},revealItems(){}});
  const pending=p.doSearch();
  p.searchText='B';p.onSearchTextChanged('B');
  a.resolve({items:[{workshopId:'1'}],nextCursor:'old'});await pending;
  assert.equal(p.items.length,0);assert.equal(ms,500);assert.deepEqual(calls,['A']);
  timer();b.resolve({items:[{workshopId:'2'}],nextCursor:'new'});
  await new Promise(resolve=>setImmediate(resolve));
  assert.deepEqual(calls,['A','B']);assert.deepEqual(writes,['B']);
  assert.equal(p.items[0].workshopId,'2');assert.equal(p.nextCursor,'new');
});
