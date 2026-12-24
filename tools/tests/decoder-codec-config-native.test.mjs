import assert from 'node:assert/strict';
import { spawnSync } from 'node:child_process';
import { mkdtempSync, mkdirSync, writeFileSync, rmSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import test from 'node:test';

test('later-keyframe decoder initialization copies bounded codec configuration and releases track formats on all paths',()=>{
 const dir=mkdtempSync(join(tmpdir(),'wpe-codec-config-'));
 try {
  const include=join(dir,'multimedia/player_framework');mkdirSync(include,{recursive:true});
  for(const name of ['native_avcodec_base.h','native_avformat.h','native_avsource.h'])writeFileSync(join(include,name),'// Host API shim.\n');
  const source=join(dir,'test.cpp'),binary=join(dir,'test');
  writeFileSync(source,`
#include <cassert>
#include <cstdint>
#include <cstddef>
#include <string>
#include <vector>
struct OH_AVSource {};struct OH_AVFormat {std::vector<uint8_t> bytes;};
const char *OH_MD_KEY_CODEC_CONFIG="codec_config";
std::string mode;int formats=0,writes=0;
OH_AVFormat *OH_AVSource_GetTrackFormat(OH_AVSource *,int track) {
 assert(track==4);if(mode=="no_track")return nullptr;++formats;
 return new OH_AVFormat{{0,0,0,1,66,1,1,16}};
}
bool OH_AVFormat_GetBuffer(OH_AVFormat *format,const char *key,uint8_t **out,size_t *size) {
 assert(key==OH_MD_KEY_CODEC_CONFIG);if(mode=="in_band")return false;
 *out=mode=="null_data"?nullptr:format->bytes.data();
 *size=mode=="empty"?0:mode=="oversize"?1024*1024+1:format->bytes.size();return true;
}
bool OH_AVFormat_SetBuffer(OH_AVFormat *format,const char *key,const uint8_t *data,size_t size) {
 ++writes;assert(key==OH_MD_KEY_CODEC_CONFIG&&data&&size<=1024*1024);
 if(mode=="write_error")return false;format->bytes.assign(data,data+size);return true;
}
void OH_AVFormat_Destroy(OH_AVFormat *format) {--formats;delete format;}
#include "decoder_codec_config.h"
int main() {
 for(const std::string name:{"normal","in_band","no_track","null_data","empty","oversize","write_error","no_destination"}) {
  mode=name;formats=writes=0;OH_AVFormat result;
  bool ok=movingclip::CopyDecoderCodecConfig(nullptr,4,mode=="no_destination"?nullptr:&result);
  assert(formats==0);assert(ok==(mode=="normal"||mode=="in_band"));
  if(mode=="normal")assert(result.bytes==std::vector<uint8_t>({0,0,0,1,66,1,1,16}));
  else assert(result.bytes.empty());
  assert(writes==((mode=="normal"||mode=="write_error")?1:0));
 }
}
`);
  const compile=spawnSync('clang++',['-std=c++17','-O2','-Wall','-Wextra','-fsanitize=address,undefined',
   '-I',dir,'-I',new URL('../../entry/src/main/cpp/movingphoto',import.meta.url).pathname,source,'-o',binary],{encoding:'utf8',timeout:30000});
  assert.equal(compile.status,0,compile.stderr);
  const run=spawnSync(binary,[],{encoding:'utf8',timeout:30000});assert.equal(run.status,0,run.stderr);
 }finally{rmSync(dir,{recursive:true,force:true});}
});
