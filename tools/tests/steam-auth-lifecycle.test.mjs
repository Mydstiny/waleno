import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { stripTypeScriptTypes } from 'node:module';
import { fileURLToPath } from 'node:url';
import { runInNewContext } from 'node:vm';
import test from 'node:test';
import { readEtsSource } from './ets-source.mjs';

const sourceUrl = new URL('../../entry/src/main/ets/services/SteamAuthService.ets', import.meta.url);
const source = readEtsSource(sourceUrl, 'utf8');
// Execute the actual service, replacing only HarmonyOS platform adapters with
// in-memory preferences and deferred HTTP responses. No Steam account is used.
const executable = stripTypeScriptTypes(
  source.replace(/^import[^\n]*;\r?\n/gm, '').replace(/\bexport\s+/g, '')
    + '\n({ saveLoginStateSync, getLoginState, clearLoginState, refreshLoginProfile });',
);

const ACCOUNT_A = '76561197960265728';
const ACCOUNT_B = '76561197960265729';

function deferred() {
  let resolve;
  const promise = new Promise((done) => { resolve = done; });
  return { promise, resolve };
}

function user(steamId, displayName = 'Local profile') {
  return {
    steamId, displayName,
    avatarUrl: 'https://avatars.steamstatic.com/local_full.jpg',
    profileLevel: 7, badgeCount: 0, badges: [], avatarFrameUrl: '',
    profileUrl: `https://steamcommunity.com/profiles/${steamId}`,
  };
}

function profileResponse(displayName) {
  return {
    responseCode: 200,
    result: `<span class="actual_persona_name">${displayName}</span>`
      + '<div class="playerAvatar"><img src="https://avatars.steamstatic.com/refreshed_full.jpg" /></div>',
  };
}

function createRuntime({ cleanup = async () => {} } = {}) {
  const values = new Map();
  const storage = new Map();
  const requests = [];
  let cookieClears = 0;
  const store = {
    getSync: (key, fallback) => values.get(key) ?? fallback,
    get: async (key, fallback) => values.get(key) ?? fallback,
    putSync: (key, value) => { values.set(key, value); },
    put: async (key, value) => { values.set(key, value); },
    delete: async (key) => { values.delete(key); },
    flushSync: () => {},
    flush: async () => {},
  };
  const auth = runInNewContext(executable, {
    preferences: {
      getPreferences: async () => store,
      getPreferencesSync: () => store,
    },
    getContext: () => ({}),
    AppStorage: {
      get: (key) => storage.get(key),
      setOrCreate: (key, value) => { storage.set(key, value); },
    },
    webview: { WebCookieManager: { clearAllCookiesSync: () => { cookieClears++; } } },
    clearSteamLibraryCache: cleanup,
    ProxyHttpPolicy: { proxyForUrl: () => false },
    hilog: { info: () => {}, warn: () => {}, error: () => {} },
    http: {
      RequestMethod: { GET: 'GET', POST: 'POST' },
      HttpDataType: { STRING: 'STRING' },
      createHttp: () => ({
        request: (url) => {
          // 扩展资料的 ?xml=1 补读不参与生命周期竞态断言，直接返回空结果。
          if (String(url).includes('?xml=1')) {
            return Promise.resolve({ responseCode: 200, result: '' });
          }
          const response = deferred();
          requests.push({ url, response });
          return response.promise;
        },
        destroy: () => {},
      }),
    },
  }, { filename: fileURLToPath(sourceUrl) });
  return { auth, values, storage, requests, cookieClears: () => cookieClears };
}

async function settleRequests() {
  await new Promise(setImmediate);
}

test('a late profile refresh cannot restore an account after logout', async () => {
  const { auth, requests, values } = createRuntime();
  auth.saveLoginStateSync(user(ACCOUNT_A));
  const refresh = auth.refreshLoginProfile(true);
  await settleRequests();
  assert.equal(requests.length, 1);
  await auth.clearLoginState();
  requests[0].response.resolve(profileResponse('Late old profile'));
  assert.equal(await refresh, null);
  assert.equal(await auth.getLoginState(), null);
  assert.equal(values.get('is_logged_in'), false);
});

test('an old account refresh cannot overwrite a newer login', async () => {
  const { auth, requests } = createRuntime();
  auth.saveLoginStateSync(user(ACCOUNT_A));
  const refresh = auth.refreshLoginProfile(true);
  await settleRequests();
  auth.saveLoginStateSync(user(ACCOUNT_B, 'New account'));
  requests[0].response.resolve(profileResponse('Old account result'));
  assert.equal(await refresh, null);
  const current = await auth.getLoginState();
  assert.equal(current.steamId, ACCOUNT_B);
  assert.equal(current.displayName, 'New account');
});

test('re-authentication of the same SteamID invalidates the previous refresh', async () => {
  const { auth, requests } = createRuntime();
  auth.saveLoginStateSync(user(ACCOUNT_A));
  const refresh = auth.refreshLoginProfile(true);
  await settleRequests();
  auth.saveLoginStateSync(user(ACCOUNT_A, 'Re-authenticated profile'));
  requests[0].response.resolve(profileResponse('Previous authorization result'));
  assert.equal(await refresh, null);
  assert.equal((await auth.getLoginState()).displayName, 'Re-authenticated profile');
});

test('concurrent callers share one profile request and one persistence event', async () => {
  const { auth, requests, storage } = createRuntime();
  auth.saveLoginStateSync(user(ACCOUNT_A));
  const first = auth.refreshLoginProfile(true);
  const second = auth.refreshLoginProfile(true);
  await settleRequests();
  const requestCount = requests.length;
  for (const request of requests) request.response.resolve(profileResponse('Refreshed once'));
  const results = await Promise.all([first, second]);
  assert.equal(requestCount, 1);
  assert.equal(results[0].displayName, 'Refreshed once');
  assert.equal(results[1].displayName, 'Refreshed once');
  assert.equal(storage.get('steamAuthVersion'), 2);
});

test('an old refresh finalizer does not detach the new account request', async () => {
  const { auth, requests } = createRuntime();
  auth.saveLoginStateSync(user(ACCOUNT_A));
  const oldRefresh = auth.refreshLoginProfile(true);
  await settleRequests();
  auth.saveLoginStateSync(user(ACCOUNT_B, 'New account'));
  const newRefresh = auth.refreshLoginProfile(true);
  await settleRequests();
  const countBeforeOldCompletes = requests.length;
  requests[0].response.resolve(profileResponse('Old account result'));
  await oldRefresh;
  const joinedRefresh = auth.refreshLoginProfile(true);
  await settleRequests();
  const requestCount = requests.length;
  for (const request of requests.slice(1)) request.response.resolve(profileResponse('New public profile'));
  const results = await Promise.all([newRefresh, joinedRefresh]);
  assert.equal(countBeforeOldCompletes, 2);
  assert.equal(requestCount, 2);
  assert.equal(results[0].steamId, ACCOUNT_B);
  assert.equal(results[1].steamId, ACCOUNT_B);
});

test('logout clears identity and cookies before asynchronous library cleanup', async () => {
  const cleanup = deferred();
  const { auth, cookieClears } = createRuntime({ cleanup: () => cleanup.promise });
  auth.saveLoginStateSync(user(ACCOUNT_A));
  const logout = auth.clearLoginState();
  await settleRequests();
  const loggedOutState = await auth.getLoginState();
  const clearsBeforeNewLogin = cookieClears();
  auth.saveLoginStateSync(user(ACCOUNT_B, 'New login during cache cleanup'));
  cleanup.resolve();
  await logout;
  assert.equal(loggedOutState, null);
  assert.equal(clearsBeforeNewLogin, 1);
  assert.equal(cookieClears(), 1);
  assert.equal((await auth.getLoginState()).steamId, ACCOUNT_B);
});
