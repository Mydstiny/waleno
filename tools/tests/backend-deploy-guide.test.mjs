import test from 'node:test';
import assert from 'node:assert/strict';
import { spawnSync } from 'node:child_process';
import { readFileSync } from 'node:fs';
import { stripTypeScriptTypes } from 'node:module';
import { fileURLToPath } from 'node:url';

const root = new URL('../../entry/src/main/ets/', import.meta.url);
const read = (path) => readFileSync(new URL(path, root), 'utf8');
const source = stripTypeScriptTypes(read('model/BackendDeploy.ets').replace(/^import .*$/gm, ''));
const deploy = await import('data:text/javascript;base64,' + Buffer.from(source).toString('base64'));
const TOKEN = '0123456789abcdef0123456789abcdef0123456789abcdef';

test('the deploy prompt makes the agent ask for the server and never asks for secrets', () => {
  const prompt = deploy.buildDeployPrompt();
  assert.match(prompt, /向我询问服务器的公网 IP 或域名、SSH 端口和用户名/);
  assert.match(prompt, /不要向我索要服务器密码/);
  assert.match(prompt, /不要向我索要 Steam 密码或验证码/);
  assert.match(prompt, /不停止、不修改我原有的服务/);
  assert.match(prompt, /WALENO_BACKEND_URL=/);
  assert.match(prompt, /WALENO_ACCESS_TOKEN=/);
});

test('the guide does not collect server addresses, ports, user names or keys', () => {
  const guide = read('components/journey/SetupJourney.ets');
  assert.doesNotMatch(guide, /private host|private port|private user\b|putSync\('(?:host|port|user)'/);
  assert.match(guide, /应用不会询问你的服务器地址、账号或密钥/);
  assert.doesNotMatch(read('model/BackendDeploy.ets'), /interface DeployTarget/);
});

test('replies are recognised on two lines, on one line, and inside code fences', () => {
  for (const reply of [`WALENO_BACKEND_URL=https://a.example\nWALENO_ACCESS_TOKEN=${TOKEN}`, `WALENO_BACKEND_URL=https://a.example,WALENO_ACCESS_TOKEN=${TOKEN}`,
    `部署完成。\n\`\`\`\nWALENO_BACKEND_URL=https://a.example\nWALENO_ACCESS_TOKEN=${TOKEN}\n\`\`\``]) {
    const found = deploy.parseBackendReply(reply);
    assert.equal(found.url, 'https://a.example');
    assert.equal(found.token, TOKEN);
  }
});

test('recognition waits until typing stops and clears the plain token from the screen', () => {
  const guide = read('components/journey/SetupJourney.ets');
  const body = guide.slice(guide.indexOf('private replyChanged('), guide.indexOf('private async verify'));
  assert.match(body, /clearTimeout\(this\.replyTimer\);\s*this\.replyTimer = setTimeout/);
  assert.match(body, /this\.reply = '';/);
});

test('plain http is only accepted for private addresses', () => {
  assert.equal(deploy.backendUrlProblem('https://a.example'), '');
  assert.notEqual(deploy.backendUrlProblem('http://a.example'), '');
  assert.equal(deploy.backendUrlProblem('http://192.168.1.8:8431'), '');
});

test('the packaged backend matches the repository sources', () => {
  const repo = fileURLToPath(new URL('../../', import.meta.url));
  const check = spawnSync('python3', ['tools/pack_backend.py', '--check'], { cwd: repo, encoding: 'utf8' });
  assert.equal(check.status, 0, check.stdout + check.stderr);
});

test('guides are sheets instead of full pages', () => {
  assert.doesNotMatch(readFileSync(new URL('../../entry/src/main/resources/base/profile/main_pages.json', import.meta.url), 'utf8'), /SetupJourney/);
  for (const page of ['SearchPage', 'Index', 'DetailPage']) { assert.match(read(`pages/${page}.ets`), /SetupJourney\(\{/); }
});
