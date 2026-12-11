#!/bin/bash
# Offscreen feasibility spike only. Does not load Wine or change the game.
set -euo pipefail
bin=$(mktemp /tmp/winmac-fg60-spike.XXXXXX); trap 'rm -f "$bin"' EXIT
/usr/bin/clang -O2 -fobjc-arc -x objective-c - -framework Foundation -framework Metal -o "$bin" <<'SRC'
#import <Foundation/Foundation.h>
#import <Metal/Metal.h>
#include <assert.h>
#include <stdint.h>
#include <math.h>
static const int W=1920,H=1080,N=24;
static const char *program=
"#include <metal_stdlib>\n"
"using namespace metal;\n"
"kernel void makeFrame(texture2d<float,access::sample> prev [[texture(0)]],\n"
" texture2d<float,access::sample> curr [[texture(1)]], texture2d<float,access::read> motion [[texture(2)]],\n"
" texture2d<float,access::write> out [[texture(3)]], constant float &t [[buffer(0)]], uint2 xy [[thread_position_in_grid]]) {\n"
" if(xy.x>=out.get_width()||xy.y>=out.get_height()) return;\n"
" constexpr sampler s(coord::pixel,address::clamp_to_edge,filter::linear);\n"
" float2 p=float2(xy)+0.5f; float2 mv=motion.read(xy).xy;\n"
" out.write(mix(prev.sample(s,p+mv*t),curr.sample(s,p-mv*(1.0f-t)),t),xy);\n"
"}\n";
// Integer deficit accumulator for constant base rates in the scheduling test.
// Cap at 3 distinct generated images per pair; drop unrecoverable backlog.
static int generated(int base, int *credit) {
    if (base >= 60) { *credit=0; return 0; }
    *credit+=60-base;
    int n=*credit/base;
    *credit%=base;
    return n<3?n:3;
}
static uint8_t pattern(int x,int y) {return (x*17+y*13)%251;}
static id<MTLTexture> tex(id<MTLDevice> dev,MTLPixelFormat fmt,MTLTextureUsage usage) {
    MTLTextureDescriptor *d=[MTLTextureDescriptor texture2DDescriptorWithPixelFormat:fmt width:W height:H mipmapped:NO];
    d.storageMode=MTLStorageModeShared;d.usage=usage;return [dev newTextureWithDescriptor:d];
}
int main(void) {@autoreleasepool {
    for (int base=12;base<=65;base++) {
        int credit=0,count=0;
        for(int i=0;i<base;i++) count+=generated(base,&credit);
        int wanted=base<15?base*3:(base<60?60-base:0);
        assert(count==wanted);
        if(base==15||base==23||base==24||base==30) printf("cadence %d real + %d generated = %d\n",base,count,base+count);
    }
    id<MTLDevice> dev=MTLCreateSystemDefaultDevice();assert(dev);
    NSError *err=nil;
    id<MTLLibrary> lib=[dev newLibraryWithSource:@(program) options:nil error:&err];
    if(!lib){fprintf(stderr,"%s\n",err.localizedDescription.UTF8String);return 1;}
    id<MTLComputePipelineState> ps=[dev newComputePipelineStateWithFunction:[lib newFunctionWithName:@"makeFrame"] error:&err];
    assert(ps);
    id<MTLTexture> prev=tex(dev,MTLPixelFormatRGBA8Unorm,MTLTextureUsageShaderRead),
        curr=tex(dev,MTLPixelFormatRGBA8Unorm,MTLTextureUsageShaderRead),
        mv=tex(dev,MTLPixelFormatRG32Float,MTLTextureUsageShaderRead);
    id<MTLTexture> out1=tex(dev,MTLPixelFormatRGBA8Unorm,MTLTextureUsageShaderWrite),
        out2=tex(dev,MTLPixelFormatRGBA8Unorm,MTLTextureUsageShaderWrite);
    assert(prev&&curr&&mv&&out1&&out2);
    uint8_t *pixels=malloc(W*H*4);float *vectors=malloc(W*H*2*sizeof(float));assert(pixels&&vectors);
    MTLRegion r=MTLRegionMake2D(0,0,W,H);
    for(int y=0;y<H;y++)for(int x=0;x<W;x++){
        NSUInteger i=y*W+x;for(int ch=0;ch<3;ch++)pixels[4*i+ch]=pattern(x,y);
        pixels[4*i+3]=255;vectors[2*i]=-12;vectors[2*i+1]=0;
    }
    [prev replaceRegion:r mipmapLevel:0 withBytes:pixels bytesPerRow:W*4];
    [mv replaceRegion:r mipmapLevel:0 withBytes:vectors bytesPerRow:W*8];free(vectors);
    for(int y=0;y<H;y++)for(int x=0;x<W;x++)for(int ch=0;ch<3;ch++)pixels[4*(y*W+x)+ch]=pattern(x<12?0:x-12,y);
    [curr replaceRegion:r mipmapLevel:0 withBytes:pixels bytesPerRow:W*4];
    id<MTLCommandQueue> q=[dev newCommandQueue];assert(q);
    double ms=0;
    for(int j=0;j<N+4;j++) {@autoreleasepool {
      id<MTLCommandBuffer> cb=[q commandBuffer];id<MTLComputeCommandEncoder> enc=[cb computeCommandEncoder];
      [enc setComputePipelineState:ps];[enc setTexture:prev atIndex:0];[enc setTexture:curr atIndex:1];[enc setTexture:mv atIndex:2];
      for(int k=1;k<=2;k++){
        float t=k/3.0f;[enc setTexture:k==1?out1:out2 atIndex:3];[enc setBytes:&t length:sizeof(t) atIndex:0];
        [enc dispatchThreads:MTLSizeMake(W,H,1) threadsPerThreadgroup:MTLSizeMake(16,8,1)];
      }
      [enc endEncoding];[cb commit];[cb waitUntilCompleted];assert(cb.status==MTLCommandBufferStatusCompleted);
      if(j>=4)ms+=(cb.GPUEndTime-cb.GPUStartTime)*1e3;
    }}
    uint64_t checked=0;
    for(int k=1;k<=2;k++){
        id<MTLTexture> out=k==1?out1:out2;
        [out getBytes:pixels bytesPerRow:W*4 fromRegion:r mipmapLevel:0];
        for(int y=0;y<H;y++)for(int x=16;x<W-16;x++){
            assert(pixels[4*(y*W+x)]==pattern(x-4*k,y));
            ++checked;
        }
    }
    free(pixels);
    printf("%s: 2 distinct 1080p frames, %llu verified pixels, %.3f ms mean GPU per pair (%d samples)\n",
           dev.name.UTF8String,(unsigned long long)checked,ms/N,N);
    return 0;
}}
SRC
"$bin"
