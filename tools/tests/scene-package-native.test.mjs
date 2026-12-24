import assert from 'node:assert/strict';
import { spawnSync } from 'node:child_process';
import { mkdtempSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { fileURLToPath } from 'node:url';
import test from 'node:test';

const compiler = ['clang++', 'g++'].find(c => spawnSync(c, ['--version']).status === 0);

function pack(magic, files) {
  const head = [], body = [];
  let offset = 0;
  const u32 = n => { const b = Buffer.alloc(4); b.writeUInt32LE(n >>> 0); return b; };
  for (const [name, data] of files) {
    const n = Buffer.from(name), d = Buffer.from(data);
    head.push(u32(n.length), n, u32(offset), u32(d.length));
    body.push(d);
    offset += d.length;
  }
  return Buffer.concat([u32(magic.length), Buffer.from(magic), u32(files.length), ...head, ...body]);
}

test('scene package, JSON and texture readers survive truncated and corrupted input', { skip: !compiler }, () => {
  const dir = mkdtempSync(join(tmpdir(), 'wpe-scene-'));
  try {
    const native = fileURLToPath(new URL('../../entry/src/main/cpp/wpscene/', import.meta.url));
    const good = join(dir, 'scene.pkg');
    // 1x1 RGBA8 贴图：TEXV/TEXI/TEXB 头加一个像素。
    const tex = Buffer.concat([Buffer.from('TEXV0005\0TEXI0001\0'), Buffer.from(new Uint32Array([0, 0, 1, 1, 1, 1, 0]).buffer),
      Buffer.from('TEXB0001\0'), Buffer.from(new Uint32Array([1, 1, 1, 1, 4]).buffer), Buffer.from([10, 20, 30, 255])]);
    writeFileSync(good, pack('PKGV0022', [['scene.json', '{"objects":[],"general":{}}'], ['materials/a.tex', tex], ['../escape', 'x']]));
    writeFileSync(join(dir, 'cli.cpp'), `#include "json.h"
#include "package.h"
#include "texture.h"
#include <cstdio>
#include <fstream>
#include <iterator>
#include <random>
using namespace wps;
static int Try(const std::string& p) {
  auto package = Package::Open(p); Bytes b; int found = 0;
  if (!package) { return 0; }
  for (const char* n : { "scene.json", "materials/a.tex", "../escape", "MATERIALS/A.TEX" }) {
    if (!package->Read(n, b)) { continue; }
    found++; Json j; Json::Parse(std::string(b.begin(), b.end()), j); TextureData image; std::string error; LoadTex(b, nullptr, image, error);
  }
  return found;
}
int main(int, char** v) {
  std::ifstream in(v[1], std::ios::binary); std::vector<char> all((std::istreambuf_iterator<char>(in)), {});
  std::printf("%d\\n", Try(v[1]));
  std::mt19937 rng(7);
  for (int i = 0; i < 3000; i++) {
    auto c = all; if (i % 2) { c.resize(rng() % c.size()); } for (int k = 0; k < i % 5; k++) { if (!c.empty()) { c[rng() % c.size()] = char(rng()); } }
    { std::ofstream out(v[2], std::ios::binary); out.write(c.data(), std::streamsize(c.size())); } Try(v[2]);
  }
  std::string deep(200000, '['); Json j; Json::Parse(deep, j);
  std::puts("survived");
}`);
    const cli = join(dir, 'cli');
    const built = spawnSync(compiler, ['-std=c++17', '-g', '-O1', '-fsanitize=address,undefined', '-fno-sanitize-recover=undefined', '-I', native,
      join(dir, 'cli.cpp'), ...['json.cpp', 'package.cpp', 'texture.cpp'].map(f => join(native, f)), '-o', cli], { encoding: 'utf8' });
    assert.equal(built.status, 0, built.stderr);
    const run = spawnSync(cli, [good, join(dir, 'bad.pkg')], { encoding: 'utf8', timeout: 60000 });
    assert.equal(run.status, 0, run.stderr);
    assert.equal(run.stdout, '3\nsurvived\n', 'finds entries case-insensitively and never the escaping one');
  } finally {
    rmSync(dir, { recursive: true, force: true });
  }
});
