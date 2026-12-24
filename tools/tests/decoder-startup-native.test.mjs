import assert from 'node:assert/strict';
import { spawnSync } from 'node:child_process';
import { mkdtempSync, mkdirSync, writeFileSync, rmSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import test from 'node:test';

test('decoder warm-up retains the first picture, reads post-header colors and cleans failures or cancellation', () => {
  const dir=mkdtempSync(join(tmpdir(),'wpe-decoder-start-'));
  try {
    const include=join(dir,'multimedia/player_framework');mkdirSync(include,{recursive:true});
    for(const h of ['native_avbuffer.h','native_avcodec_videodecoder.h','native_avdemuxer.h','native_averrors.h','native_avformat.h'])writeFileSync(join(include,h),'// Host API shim.\n');
    const source=join(dir,'test.cpp'),exe=join(dir,'test');
    writeFileSync(source,`
#include <atomic>
#include <cstdint>
#include <cassert>
#include <string>
struct OH_AVCodec {};struct OH_AVDemuxer {};struct OH_AVFormat {};
struct OH_AVCodecBufferAttr {int64_t pts=0;int size=0,offset=0;uint32_t flags=0;};
struct OH_AVBuffer {OH_AVCodecBufferAttr attr;};
constexpr int AV_ERR_OK=0,AV_ERR_TRY_AGAIN_LATER=1,AV_ERR_STREAM_CHANGED=2,FAIL=3;
constexpr int AVCODEC_BUFFER_FLAGS_EOS=1;
constexpr const char *OH_MD_KEY_MATRIX_COEFFICIENTS="matrix",*OH_MD_KEY_COLOR_PRIMARIES="primary",
 *OH_MD_KEY_TRANSFER_CHARACTERISTICS="transfer",*OH_MD_KEY_RANGE_FLAG="range",
 *OH_MD_KEY_VIDEO_STRIDE="stride",*OH_MD_KEY_VIDEO_SLICE_HEIGHT="slice";
std::string scenario;int queries=0,reads=0,pushes=0,freed=0,formats=0;bool pictureReady=false;
std::atomic<bool> cancelled{false};OH_AVBuffer input;
int OH_VideoDecoder_QueryInputBuffer(OH_AVCodec *,uint32_t *idx,int64_t) {
 *idx=7;if(scenario=="input_error")return FAIL;return scenario=="timeout"?AV_ERR_TRY_AGAIN_LATER:AV_ERR_OK;
}
OH_AVBuffer *OH_VideoDecoder_GetInputBuffer(OH_AVCodec *,uint32_t idx){assert(idx==7);return scenario=="no_input"?nullptr:&input;}
int OH_AVDemuxer_ReadSampleBuffer(OH_AVDemuxer *,int track,OH_AVBuffer *b) {
 assert(track==4);++reads;b->attr={0,10,0,(scenario=="eos"||scenario=="write_attr")?1U:0U};
 if(scenario=="past_end")b->attr.pts=2500001;return scenario=="read_error"?FAIL:AV_ERR_OK;
}
int OH_AVBuffer_GetBufferAttr(OH_AVBuffer *b,OH_AVCodecBufferAttr *a){*a=b->attr;return scenario=="read_attr"?FAIL:AV_ERR_OK;}
int OH_AVBuffer_SetBufferAttr(OH_AVBuffer *b,OH_AVCodecBufferAttr *a){b->attr=*a;return scenario=="write_attr"?FAIL:AV_ERR_OK;}
int OH_VideoDecoder_PushInputBuffer(OH_AVCodec *,uint32_t idx){assert(idx==7);++pushes;return scenario=="push_error"?FAIL:AV_ERR_OK;}
int OH_VideoDecoder_QueryOutputBuffer(OH_AVCodec *,uint32_t *idx,int64_t) {
 ++queries;if(scenario=="output_error")return FAIL;
 if(scenario=="cancel_wait"&&queries==2)cancelled.store(true);
 if(scenario=="cancel_wait"||scenario=="timeout")return AV_ERR_TRY_AGAIN_LATER;
 if(queries==1&&scenario!="without_event")return AV_ERR_STREAM_CHANGED;
 *idx=99;pictureReady=true;return AV_ERR_OK;
}
OH_AVFormat *OH_VideoDecoder_GetOutputDescription(OH_AVCodec *) {
 assert(pictureReady);if(scenario=="no_format")return nullptr;++formats;return new OH_AVFormat;
}
bool OH_AVFormat_GetIntValue(OH_AVFormat *,const char *key,int32_t *v) {
 if(scenario=="unspecified")return false;
 const std::string k=key;*v=k=="range"?(scenario=="full_range"?1:0):k=="stride"?128:k=="slice"?96:6;return true;
}
void OH_AVFormat_Destroy(OH_AVFormat *p){--formats;delete p;}
int OH_VideoDecoder_FreeOutputBuffer(OH_AVCodec *,uint32_t idx){assert(idx==99);++freed;return AV_ERR_OK;}
#include "decoder_startup.h"
int main() {
 for(const std::string name:{"normal","without_event","full_range","unspecified","eos","past_end",
   "input_error","no_input","read_error","read_attr","write_attr","push_error","output_error","no_format","cancel_wait","timeout","cancelled"}) {
  scenario=name;queries=reads=pushes=freed=formats=0;pictureReady=false;cancelled.store(name=="cancelled");
  auto r=movingclip::PrimeVideoDecoder(nullptr,nullptr,4,2000000,cancelled,5);
  using S=movingclip::DecoderStartStatus;
  if(name=="normal"||name=="without_event"||name=="full_range"||name=="unspecified"||name=="eos"||name=="past_end") {
   assert(r.status==S::Ok&&r.outputIndex==99&&freed==0);
   assert(reads==(name=="without_event"||name=="eos"||name=="past_end"?1:2));
   if(name=="unspecified")assert(r.matrix==-1&&r.primaries==-1&&r.transfer==-1&&r.range==-1&&r.stride==0&&r.slice==0);
   else assert(r.matrix==6&&r.primaries==6&&r.transfer==6&&r.range==(name=="full_range"?1:0)&&r.stride==128&&r.slice==96);
   assert(r.inputEos==(name=="eos"||name=="past_end"));
   // The caller receives the original picture, rather than an already-freed or second buffer.
   OH_VideoDecoder_FreeOutputBuffer(nullptr,r.outputIndex);assert(freed==1);
  } else if(name=="cancelled"||name=="cancel_wait")assert(r.status==S::Cancelled&&freed==0);
  else if(name=="timeout")assert(r.status==S::Timeout&&queries==5&&reads==0);
  else if(name=="no_input"||name=="read_error"||name=="read_attr")assert(r.status==S::ReadFailed&&freed==0);
  else assert(r.status==S::CodecFailed&&freed==(name=="no_format"?1:0));
  assert(formats==0);
 }
}
`);
    const native=new URL('../../entry/src/main/cpp/movingphoto',import.meta.url).pathname;
    const compile=spawnSync('clang++',['-std=c++17','-Wall','-Wextra','-fsanitize=address,undefined','-I',dir,'-I',native,source,'-o',exe],{encoding:'utf8',timeout:30000});
    assert.equal(compile.status,0,compile.stderr);
    const run=spawnSync(exe,[],{encoding:'utf8',timeout:30000});assert.equal(run.status,0,run.stderr);
  } finally {rmSync(dir,{recursive:true,force:true});}
});
