#include <cassert>
#include <future>
#include <thread>
#include <iostream>
#include "frame_stream_queue.h"
namespace movingclip { std::atomic<bool> g_cancel{false};std::atomic<int> g_progressPermille{0}; }
using movingclip::FrameStreamQueue;
std::array<uint8_t,40> header(uint32_t count=720) {
  std::array<uint8_t,40> h{};std::memcpy(h.data(),"WPEF",4);
  const uint32_t fields[]={1,2,2,2,count,1,6,0,0};
  for(size_t i=0;i<9;i++)for(size_t j=0;j<4;j++)h[4+i*4+j]=uint8_t(fields[i]>>(j*8));return h;
}
int main() {
  const auto h=header();FrameStreamQueue q(h.data(),h.size());assert(q.Valid()&&q.FrameBytes()==6&&q.Count()==720);
  assert(q.Reserve(0));assert(!q.Reserve(0));assert(q.Push(std::vector<uint8_t>(6,1),movingclip::g_cancel));q.ReleaseReservation();
  assert(!q.Reserve(2));assert(q.Reserve(1));
  auto blocked=std::async(std::launch::async,[&]{return q.Push(std::vector<uint8_t>(6,2),movingclip::g_cancel);});
  assert(blocked.wait_for(std::chrono::milliseconds(20))==std::future_status::timeout);
  std::array<uint8_t,40> readHeader{};assert(q.Read(readHeader.data(),40)&&readHeader==h);
  uint8_t pixel[6]{};assert(q.Read(pixel,6)&&pixel[0]==1);assert(blocked.get());q.ReleaseReservation();
  assert(q.Read(pixel,6)&&pixel[0]==2);q.Abort();assert(!q.Reserve(2)&&!q.Read(pixel,6));
  FrameStreamQueue sequence(h.data(),40);std::thread producer([&]{for(uint32_t i=0;i<720;i++){
    assert(sequence.Reserve(i));assert(sequence.Push(std::vector<uint8_t>(6,uint8_t(i)),movingclip::g_cancel));sequence.ReleaseReservation();}});
  assert(sequence.Read(readHeader.data(),40));for(uint32_t i=0;i<720;i++){assert(sequence.Read(pixel,6));for(auto b:pixel)assert(b==uint8_t(i));}
  producer.join();assert(!sequence.Read(pixel,6));sequence.Abort();
  FrameStreamQueue cancel(h.data(),40);assert(cancel.Read(readHeader.data(),40));
  auto waiting=std::async(std::launch::async,[&]{return cancel.Read(pixel,6);});
  assert(waiting.wait_for(std::chrono::milliseconds(20))==std::future_status::timeout);movingclip::g_cancel.store(true);
  assert(waiting.wait_for(std::chrono::seconds(1))==std::future_status::ready&&!waiting.get());cancel.Abort();movingclip::g_cancel.store(false);
  for(uint32_t count:{0u,1u,18001u}){const auto bad=header(count);FrameStreamQueue invalid(bad.data(),40);assert(!invalid.Valid());}
  auto rgba=h;rgba[24]=2;FrameStreamQueue invalid(rgba.data(),40);assert(!invalid.Valid());
  auto huge=h;huge[31]=1;FrameStreamQueue mismatch(huge.data(),40);assert(!mismatch.Valid());
  std::cout<<"QUEUE_BACKPRESSURE_ORDER_ABORT_CANCEL_AND_BOUNDS_PASS\n";
}
