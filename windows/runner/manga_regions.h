#pragma once
#include <algorithm>
#include <cmath>
#include <cstdint>
#include <vector>

// Locate enclosed lettering on white speech balloons. Work on a bounded
// grayscale page in the short-lived OCR process, never the original archive.
namespace manga {
struct Box {
  int x, y, right, bottom, pixels;
  int width() const { return right-x; }
  int height() const { return bottom-y; }
  void add(int xx,int yy) {
    if (xx<x) x=xx;
    if (xx>=right) right=xx+1;
    if (yy<y) y=yy;
    if (yy>=bottom) bottom=yy+1;
    ++pixels;
  }
};

// 8-connected flood fill. Scratch buffers are reused for the page and glyphs.
inline Box flood(std::vector<uint8_t>& mask, int w, int h, int start,
                 std::vector<int>& queue) {
  Box out{w,h,0,0,0};
  queue.clear();
  queue.push_back(start);
  mask[start]=2;
  for (size_t at=0;at<queue.size();++at) {
    const int idx=queue[at], x=idx%w, y=idx/w;
    out.add(x,y);
    for (int yy=y-1;yy<=y+1;++yy) {
      if (yy<0||yy>=h) continue;
      for (int xx=x-1;xx<=x+1;++xx) {
        if (xx<0||xx>=w) continue;
        const int next=yy*w+xx;
        if (mask[next]!=1) continue;
        mask[next]=2;
        queue.push_back(next);
      }
    }
  }
  return out;
}

inline std::vector<Box> find(const std::vector<uint8_t>& gray,int w,int h) {
  std::vector<Box> boxes;
  if (w<90||h<90||w>20000||h>20000||w*h>8000000) return boxes;
  std::vector<uint8_t> white(gray.size()),ink;
  for (size_t i=0;i<gray.size();++i) white[i]=gray[i]>230?1:0;
  std::vector<int> outer,inner;
  for(int i=0;i<w*h;++i) {
    if(white[i]!=1) continue;
    const Box b=flood(white,w,h,i,outer);
    const int bw=b.width(),bh=b.height();
    const int area=bw*bh;
    if (b.x==0||b.y==0||b.right>=w||b.bottom>=h||
        bw<w*.035||bh<h*.04||bw>w*.35||bh>h*.4||
        b.pixels<area*.37||b.pixels>area*.88||b.pixels<w*h*.0025) continue;
    // Everything outside this connected white interior touches its bounding
    // edge. Only small islands fully enclosed by the bubble are lettering.
    ink.assign(area,1);
    for (int k:outer) ink[(k/w-b.y)*bw + (k%w-b.x)]=0;
    Box text{w,h,0,0,0};
    for(int k=0;k<area;++k) {
      if(ink[k]!=1) continue;
      const auto mark=flood(ink,bw,bh,k,inner);
      if(mark.x==0||mark.y==0||mark.right>=bw||mark.bottom>=bh||
        mark.pixels<=w*w*.00001||mark.width()>=w*.085||mark.height()>=w*.085||
        mark.width()<=w*.0025||mark.height()<=w*.0025) continue;
      text.add(b.x+mark.x,b.y+mark.y);
      text.add(b.x+mark.right-1,b.y+mark.bottom-1);
    }
    if(text.pixels<12||text.width()<w*.014||text.height()<h*.025)continue;
    text.x=text.x>4?text.x-4:0;
    text.y=text.y>4?text.y-4:0;
    text.right=text.right+4<w?text.right+4:w;
    text.bottom=text.bottom+4<h?text.bottom+4:h;
    boxes.push_back(text);
  }
  std::stable_sort(boxes.begin(),boxes.end(),[](const Box& a,const Box& b){
    return a.pixels>b.pixels;
  });
  if (boxes.size()>24) boxes.resize(24);
  return boxes;
}

inline std::vector<uint8_t> crop(const std::vector<uint8_t>& gray, int w,
    const Box& b,int& cw,int& ch) {
  const int bw=b.width(),bh=b.height();
  const int shorter=bw<bh?bw:bh, longer=bw>bh?bw:bh;
  const double factor=std::clamp((std::max)(88.0/shorter,280.0/longer),
                                 1.0,3.0);
  const double scale=(std::min)(factor,1800.0/longer);
  cw=static_cast<int>(std::ceil(bw*scale))+32;
  ch=static_cast<int>(std::ceil(bh*scale))+32;
  std::vector<uint8_t> pixels(cw*ch,255);
  for (int y=0;y<ch-32;++y) {
    const double sy=std::clamp((y+.5)*bh/(ch-32)-.5,0.,double(bh-1));
    const int top=static_cast<int>(sy),bot=top+1<bh?top+1:top;
    for(int x=0;x<cw-32;++x) {
      const double sx=std::clamp((x+.5)*bw/(cw-32)-.5,0.,double(bw-1));
      const int left=static_cast<int>(sx),right=left+1<bw?left+1:left;
      auto row=[&](int yy) {
        const int pos=(b.y+yy)*w+b.x;
        return (1.-(sx-left))*gray[pos+left]+(sx-left)*gray[pos+right];
      };
      pixels[(y+16)*cw+x+16]=static_cast<uint8_t>((1.-(sy-top))*row(top)+(sy-top)*row(bot)+.5);
    }
  }
  return pixels;
}
}  // namespace manga
