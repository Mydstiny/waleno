import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { readEtsSource } from './ets-source.mjs';
import { stripTypeScriptTypes } from 'node:module';
import { fileURLToPath } from 'node:url';
import { runInNewContext } from 'node:vm';
import test from 'node:test';

const source = readEtsSource(new URL('../../entry/src/main/ets/components/SteamLibraryBridge.ets', import.meta.url),
  'utf8',
);
const start = source.indexOf('export interface SteamLibraryMergeResult');
const end = source.indexOf('/**\n * 从当前页面 DOM 提取 workshop ID 列表。', start);
assert.ok(start >= 0 && end > start);
const {
  mergeSteamLibraryIds, firstLibraryCursor, readLibraryWindowPage,
  isSteamLoginPageUrl,
  isEquivalentSteamLibraryUrl,
  classifySteamLibraryPageStatus,
} = runInNewContext(
  stripTypeScriptTypes(
    'const MAX_LIBRARY_IDS = 200, MAX_LIBRARY_PAGES = 20;\n'
      + source.slice(start, end).replace(/\bexport\s+/g, '')
      + '\n({ mergeSteamLibraryIds, firstLibraryCursor, readLibraryWindowPage, isSteamLoginPageUrl, isEquivalentSteamLibraryUrl, classifySteamLibraryPageStatus });',
  ),
  {},
  { filename: fileURLToPath(new URL('../../entry/src/main/ets/components/SteamLibraryBridge.ets', import.meta.url)) },
);

test('merges and de-duplicates paged Steam library IDs', () => {
  assert.deepEqual(
    JSON.parse(JSON.stringify(mergeSteamLibraryIds(['100', '200'], ['200', '300', 'invalid', '300']))),
    { ids: ['100', '200', '300'], addedCount: 1 },
  );
});

test('caps paged Steam library IDs and retains only numeric IDs', () => {
  assert.deepEqual(
    JSON.parse(JSON.stringify(mergeSteamLibraryIds([], ['1', '2', '3', '4'], 3))),
    { ids: ['1', '2', '3'], addedCount: 3 },
  );
  assert.match(source, /subscriptionsUrl\(page: number = 1\)/);
  assert.match(source, /favoritesUrl\(page: number = 1\)/);
  assert.match(source, /browsefilter=mysubscriptions/);
  assert.match(source, /buildSteamOfficialCommunityUrl\(/);
  assert.doesNotMatch(source, /buildSteamCommunityUrl\(/);
  assert.match(source, /page - start\.page \+ 1 >= pageLimit/);
  assert.match(source, /this\.onIdsExtracted\(this\.collectedIds, this\.expectedSteamId, step\.continuation\)/);
});

test('recognizes Steam login redirects without mistaking workshop paths for login', () => {
  assert.equal(isSteamLoginPageUrl('https://steamcommunity.com/login/?redir=/my/subscriptions/'), true);
  assert.equal(isSteamLoginPageUrl('https://mirror.example/openid/loginform/'), true);
  assert.equal(isSteamLoginPageUrl('https://mirror.example/login/home/'), true);
  assert.equal(isSteamLoginPageUrl('https://mirror.example/my/subscriptions/?appid=431960'), false);
  assert.equal(isSteamLoginPageUrl('https://mirror.example/workshop/login-guide/'), false);
});

test('accepts mirror-to-official library redirects but rejects unrelated hosts', () => {
  assert.equal(
    isEquivalentSteamLibraryUrl(
      'https://steamcommunity.com/my/subscriptions/?appid=431960&p=2',
      'https://mirror.example/my/subscriptions/?appid=431960&p=2',
      'https://mirror.example',
    ),
    true,
  );
  assert.equal(
    isEquivalentSteamLibraryUrl(
      'https://evil.example/my/subscriptions/?appid=431960&p=2',
      'https://mirror.example/my/subscriptions/?appid=431960&p=2',
      'https://mirror.example',
    ),
    false,
  );
  assert.equal(
    isEquivalentSteamLibraryUrl(
      'https://steamcommunity.com/my/subscriptions/?p=1&appid=431960',
      'https://steamcommunity.com/my/subscriptions/?appid=431960',
      'https://steamcommunity.com',
    ),
    true,
  );
  assert.equal(
    isEquivalentSteamLibraryUrl(
      'https://steamcommunity.com/my/subscriptions/?appid=431960&l=schinese',
      'https://steamcommunity.com/my/subscriptions/?appid=431960&p=1',
      'https://steamcommunity.com',
    ),
    true,
  );
});

test('rejects same-host Steam pages outside the active library route', () => {
  assert.equal(
    isEquivalentSteamLibraryUrl(
      'https://steamcommunity.com/id/example/myworkshopfiles/?appid=431960',
      'https://steamcommunity.com/my/subscriptions/?appid=431960',
      'https://steamcommunity.com',
    ),
    false,
  );
  assert.equal(
    isEquivalentSteamLibraryUrl(
      'https://steamcommunity.com/id/example/myworkshopfiles/?appid=431960&browsefilter=mysubscriptions',
      'https://steamcommunity.com/my/subscriptions/?appid=431960',
      'https://steamcommunity.com',
    ),
    true,
  );
  assert.equal(
    isEquivalentSteamLibraryUrl(
      'https://steamcommunity.com/id/example/myworkshopfiles?appid=431960&browsefilter=mysubscriptions',
      'https://steamcommunity.com/my/subscriptions/?appid=431960',
      'https://steamcommunity.com',
    ),
    true,
  );
  assert.equal(
    isEquivalentSteamLibraryUrl(
      'https://steamcommunity.com/id/example/myworkshopfiles/?appid=431960&browsefilter=myfavorites',
      'https://steamcommunity.com/my/myworkshopfiles/?appid=431960&browsefilter=myfavorites',
      'https://steamcommunity.com',
    ),
    true,
  );
  assert.equal(
    isEquivalentSteamLibraryUrl(
      'https://steamcommunity.com/my/myworkshopfiles/?appid=431960&browsefilter=mysubscriptions',
      'https://steamcommunity.com/my/myworkshopfiles/?appid=431960&browsefilter=myfavorites',
      'https://steamcommunity.com',
    ),
    false,
  );
});

test('classifies protected and unavailable pages instead of treating them as empty libraries', () => {
  assert.equal(
    classifySteamLibraryPageStatus(
      'https://mirror.example/my/subscriptions/?appid=431960',
      'Steam Community',
      'Please sign in to view your subscriptions',
      'https://mirror.example',
    ),
    'login',
  );
  assert.equal(
    classifySteamLibraryPageStatus(
      'https://mirror.example/my/subscriptions/?appid=431960',
      'Steam Community',
      '503 Service Unavailable',
      'https://mirror.example',
    ),
    'unavailable',
  );
  assert.equal(
    classifySteamLibraryPageStatus(
      'https://mirror.example/my/subscriptions/?appid=431960',
      'My subscriptions',
      'You have no subscriptions.',
      'https://mirror.example',
    ),
    'ready',
  );
});

test('guards asynchronous page extraction by operation generation', () => {
  assert.match(source, /private operationSequence: number = 0/);
  assert.match(source, /private isCurrentOperation\(operationSequence: number\): boolean/);
  assert.match(source, /this\.executeExtraction\(operationSequence\)/);
  assert.match(source, /this\.extractIdsFromPage\(operationSequence\)/);
  assert.match(source, /this\.operationSequence \+= 1;/);
  assert.match(source, /classifySteamLibraryPageStatus\([\s\S]*buildSteamOfficialCommunityUrl\('\/'\)/);
  assert.match(source, /isEquivalentSteamLibraryUrl\(/);
  assert.match(source, /@StorageProp\('appInBackground'\) @Watch\('onAppBackgroundChange'\)/);
  assert.match(source, /private pausedOperation: string = 'none'/);
  assert.match(source, /private onAppBackgroundChange\(\): void/);
  assert.match(source, /this\.pausedOperation = this\.currentOp;/);
  assert.match(source, /this\.loadSubscriptions\(this\.expectedSteamId, this\.windowStart\);/);
  assert.match(source, /this\.loadFavorites\(this\.expectedSteamId, this\.windowStart\);/);
  assert.match(source, /private bridgeReadyNotified: boolean = false/);
  assert.match(source, /private notifyBridgeReady\(\): void/);
  assert.match(source, /this\.notifyBridgeReady\(\);[\s\S]*return;/);
  assert.match(source, /this\.bridgeReadyTimer = setTimeout/);
  assert.match(source, /\.onPageEnd\(\(event\) => \{[\s\S]*this\.isCurrentTargetPage\(event\.url\)/);
  assert.match(source, /private isCurrentTargetPage\(completedUrl: string = ''\)/);
  assert.doesNotMatch(source, /function isAllowedSteamCommunityUrl\(/);
  assert.doesNotMatch(source, /\|\| isAllowedSteamCommunityUrl\(/);
  assert.match(source, /isSteamLoginPageUrl\(event\.url\)[\s\S]*Steam 登录已失效/);
});

test('WebView load errors reset the bridge and explain the proxy retry path', () => {
  assert.match(source, /\.onErrorReceive\(\(event\) => \{[\s\S]*event\.request\.isMainFrame\(\)/);
  assert.match(source, /if \(!isMainFrame\) \{[\s\S]*return;/);
  assert.match(source, /this\.cancelLoad\(\);/);
  assert.match(source, /Steam 社区页面无法打开，请检查网络加速/);
});

test('user library bridge exposes a real viewport instead of a 1px WebView', () => {
  assert.match(source, /STEAM_LIBRARY_BRIDGE_VIEWPORT_HEIGHT: number = 320/);
  assert.match(source, /@State private webSource: string = 'about:blank'/);
  assert.match(source, /Web\(\{ src: this\.webSource, controller: this\.webController \}\)/);
  assert.match(source, /this\.webSource = this\.targetUrl;/);
  assert.match(source, /BRIDGE_READY_FALLBACK_MS: number = 5000/);
});

test('HTML fallback extraction stays scoped to Wallpaper Engine appid', () => {
  assert.match(source, /function hasWallpaperEngineAppId\(context\)/);
  assert.match(source, /pageIsWallpaperEngine/);
  assert.match(source, /appid !== '431960' && !\(appid === '' && pageIsWallpaperEngine\)/);
  assert.ok(source.includes(String.raw`var htmlPattern = /sharedfiles\\/filedetails\\/\\?id=(\\d+)/g;`));
  assert.match(source, /htmlPattern\.exec\(html\)/);
  assert.match(source, /pageIsWallpaperEngine \|\| hasWallpaperEngineAppId\(html\.substring\(contextStart, contextEnd\)\)/);
  assert.match(source, /appendId\(htmlMatch\[1\]\)/);
  assert.doesNotMatch(source, /document\.documentElement\.innerHTML\.match\([\s\S]*ids\.push\(htmlId\[1\]\)/);
});

test('Steam explicit library empty is scoped to the official inventory message in English and Chinese', () => {
  const start = source.indexOf('const PAGE_STATUS_SCRIPT: string = ');
  const end = source.indexOf('\n`;', start) + 3;
  const script = runInNewContext(stripTypeScriptTypes(source.slice(start, end) + '\nPAGE_STATUS_SCRIPT;'));
  for (const [message, empty] of [
    ['No matching files were found for Fixture.', true],
    ['未找到符合 Fixture 的文件。', true],
    ['This profile is private.', false], ['', false],
  ]) {
    const status = JSON.parse(runInNewContext(script, {
      document: { title: '', body: {innerText:'Library'}, readyState:'complete',
        querySelector(selector) {
          return selector.includes('#no_items .inventory_msg_content') && message ? {textContent:message} : null;
        }, querySelectorAll: () => [] },
      window: { location:{href:'https://steamcommunity.com/my/myworkshopfiles/'} },
    }));
    assert.equal(status.explicitEmpty, empty, message);
  }
});


for (const length of [0,1,199,200,201,475]) test('bounded windows preserve '+length+' IDs with overlap', () => {
  const sourceIds = Array.from({length}, (_,i)=>String(i+1));
  const pages = [];
  for (let n=0;n<sourceIds.length;n+=17) {
    pages.push(sourceIds.slice(Math.max(0,n-1),n+17));
  }
  let cursor=firstLibraryCursor();
  const output=[], sizes=[];
  do {
    let group=[], page=cursor.page;
    for (;;) {
      const step=readLibraryWindowPage(group,pages[page-1]??[],page,cursor);
      assert.equal(step.error,'');
      group=step.ids;
      if (step.followingPage) { page++; continue; }
      sizes.push(group.length);
      output.push(...group);
      cursor=step.continuation;
      break;
    }
  } while (cursor);
  if (length===475) assert.deepEqual(sizes,[200,200,75]);
  assert.ok(sizes.every(size=>size<=200));
  assert.deepEqual(output,sourceIds);
});

test('page cap, exact item cap, empty terminal page and changed mid-page boundary remain distinct', () => {
  const first=firstLibraryCursor();
  const one=readLibraryWindowPage([],['11','12'],1,first,200,1);
  assert.equal(one.continuation.page,2);
  assert.equal(one.continuation.after,'');
  const done=readLibraryWindowPage([],[],2,one.continuation,200,1);
  assert.deepEqual(Array.from(done.ids),[]);
  assert.equal(done.continuation,null);
  const cut=readLibraryWindowPage([],['11','12','13'],1,first,2,20);
  assert.equal(cut.continuation.after,'12');
  const resumed=readLibraryWindowPage([],['11','12','13'],1,cut.continuation,2,20);
  assert.deepEqual(Array.from(resumed.ids),['13']);
  assert.ok(readLibraryWindowPage([],['11','13'],1,cut.continuation,2,20).error);
  const exact=readLibraryWindowPage([],['11','12'],1,first,2,20);
  assert.equal(exact.continuation.page,2);
  assert.ok(readLibraryWindowPage([],['11','12'],2,exact.continuation,2,1).error);
});
