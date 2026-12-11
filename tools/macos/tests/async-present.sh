#!/bin/sh
# Run the actual host queue and Metal copy shader on a Mac, without Wine, a
# game or a window. Only Core Animation acquisition/scanout is substituted.
set -eu
cd "$(dirname "$0")/../../.."
bin=$(mktemp "${TMPDIR:-/tmp}/winmac-fg-test.XXXXXX")
trap 'rm -f "$bin"' EXIT
{ sed -n '/^\/\/ The unix side/,/^OBJC$/{ /^OBJC$/!p; }' tools/macos/metal-bridge.sh
cat <<'MAIN'

#define CHECK(x) do { if (!(x)) { fprintf(stderr, "FAIL at %d: %s\n", __LINE__, #x); exit(1); } } while (0)
static id<MTLTexture> outputs[2];
static double holds[2];
static unsigned acquired, displayed, failmask;
static CGSize probe_size;
static dispatch_semaphore_t entered, release_surface;

static id<MTLTexture> test_texture(NSUInteger w, NSUInteger h) {
    MTLTextureDescriptor *td = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatBGRA8Unorm
                                   width:w height:h mipmapped:NO];
    td.storageMode = MTLStorageModeShared;
    td.usage = MTLTextureUsageRenderTarget | MTLTextureUsageShaderRead;
    return [device newTextureWithDescriptor:td];
}
@interface FakeDrawable : NSObject
@property(strong) id<MTLTexture> texture;
@end
@implementation FakeDrawable
@end
@interface FakeLayer : NSObject
@end
@implementation FakeLayer
- (CGSize)drawableSize { return probe_size; }
- (BOOL)allowsNextDrawableTimeout { return YES; }
- (MTLPixelFormat)pixelFormat { return MTLPixelFormatBGRA8Unorm; }
- (id)nextDrawable {
    unsigned idx = acquired++;
    CHECK(idx < 2);
    if (release_surface && idx == 0) {
        dispatch_semaphore_signal(entered);
        CHECK(!dispatch_semaphore_wait(release_surface, dispatch_time(DISPATCH_TIME_NOW, 4*NSEC_PER_SEC)));
    }
    if (failmask & (1u << idx)) return nil;
    FakeDrawable *d = [FakeDrawable new];
    d.texture = test_texture(probe_size.width, probe_size.height);
    return d;
}
@end

// Forward all device/queue/encoder/execution work to the real Metal driver.
// Substitute only the two CAMetalDrawable presentation calls (no display).
@interface DisplayCB : NSObject
@property(strong) id<MTLCommandBuffer> real;
@end
@implementation DisplayCB
- (id)forwardingTargetForSelector:(SEL)s { return self.real; }
- (void)presentDrawable:(FakeDrawable *)d afterMinimumDuration:(double)t {
    CHECK(displayed < 2); outputs[displayed] = d.texture; holds[displayed++] = t;
}
- (void)presentDrawable:(FakeDrawable *)d { [self presentDrawable:d afterMinimumDuration:0]; }
@end
@interface DisplayQueue : NSObject
@property(strong) id<MTLCommandQueue> real;
@end
@implementation DisplayQueue
- (id)commandBuffer { DisplayCB *c = [DisplayCB new]; c.real = [self.real commandBuffer]; return c; }
@end

static uint8_t pattern(NSUInteger i, int val) { return (uint8_t)(i*53 + (i/4)*7 + val); }
static id<MTLCommandBuffer> paint(id<MTLTexture> dst, int val) {
    NSUInteger w = dst.width, h = dst.height, len = 4*w*h;
    uint8_t *bytes = malloc(len);
    for (NSUInteger i=0; i<len; i++) bytes[i]=pattern(i,val);
    id<MTLTexture> src = test_texture(w,h);
    [src replaceRegion:MTLRegionMake2D(0,0,w,h) mipmapLevel:0 withBytes:bytes bytesPerRow:4*w];
    free(bytes);
    id<MTLCommandBuffer> b = [queue commandBuffer];
    id<MTLBlitCommandEncoder> e = [b blitCommandEncoder];
    [e copyFromTexture:src toTexture:dst]; [e endEncoding]; [b commit]; return b;
}
static void check_image(unsigned n, int val) {
    id<MTLTexture> t=outputs[n]; CHECK(t);
    NSUInteger w=t.width, h=t.height, len=4*w*h;
    uint8_t *raw=malloc(len); [t getBytes:raw bytesPerRow:4*w fromRegion:MTLRegionMake2D(0,0,w,h) mipmapLevel:0];
    for (NSUInteger i=0;i<len;i++) CHECK(raw[i]==pattern(i,val));
    free(raw);
}
static void reset_probes(void) {
    displayed=acquired=failmask=0; outputs[0]=outputs[1]=nil; holds[0]=holds[1]=-1;
    release_surface=nil; entered=nil; atomic_store(&ap_misses,0);
}
int main(void) { @autoreleasepool {
    unsetenv("WINMAC_FG_PACING"); CHECK(!fg_balanced_pacing());
    setenv("WINMAC_FG_PACING","balanced",1); CHECK(fg_balanced_pacing());
    CHECK(fg_pace_seconds(0.008,0)==0.004 && fg_pace_seconds(0.008,1)==0.004);
    CHECK(fabs(fg_pace_seconds(1./30,0)-0.35/30)<1e-12 && fabs(fg_pace_seconds(1./30,1)-0.5/30)<1e-12);
    CHECK(fg_pace_seconds(0.060,0)==0.014 && fg_pace_seconds(0.060,1)==0.030);
    CHECK(fg_pace_seconds(0.125,1)==0.030);
    puts("PASS unchanged default pacing and balanced interval/cap; display sync not overridden");
    for (unsigned fps=15;fps<=60;++fps) {
        double credit=0; unsigned inserts=0;
        for (unsigned i=0;i<fps;++i) inserts+=adaptive_count(1.0/fps,0,&credit);
        CHECK(inserts+fps==60);
    }
    double credit=0.9;
    CHECK(adaptive_count(0.043,1,&credit)==0 && credit==0);
    CHECK(adaptive_count(0.2,0,&credit)==0);
    puts("PASS Adaptive 60 cadence at 15–60 base FPS and history-reset fallback");
    double first, deadline;
    CHECK(adaptive_schedule(2, 10.0, 10.044, &first, &deadline)==2);
    CHECK(first > 10.044 && first+2.0*adaptive_step <= deadline + 1e-9);
    CHECK(adaptive_schedule(1, 20.0, 20.010, &first, &deadline)==1);
    CHECK(fabs(first-(20.0+adaptive_step))<1e-9);
    CHECK(adaptive_schedule(3, 30.0, 30.060, &first, &deadline)==2);
    CHECK(first > 30.060 && first+2.0*adaptive_step <= deadline + 1e-9);
    puts("PASS expired slots rebase and extra real-frame hold stays bounded");


    device=MTLCreateSystemDefaultDevice(); CHECK(device);
    unsetenv("WINMAC_ASYNC_PRESENT"); CHECK(!async_fg_requested());
    setenv("WINMAC_ASYNC_PRESENT","0",1); CHECK(!async_fg_requested());
    setenv("WINMAC_ASYNC_PRESENT","1",1); CHECK(async_fg_requested());
    queue=[device newCommandQueue]; CHECK(queue && make_present_pipeline() && ap_copy_pipe);
    if (adaptive_fg_on()) CHECK(adaptive_fg_pipe);
    CAMetalLayer *l=(CAMetalLayer *)[FakeLayer new]; probe_size=CGSizeMake(64,8); CHECK(ap_prepare(l));
    DisplayQueue *proxy=[DisplayQueue new]; proxy.real=ap_display; ap_display=(id<MTLCommandQueue>)proxy;
    reset_probes();
    release_surface=dispatch_semaphore_create(0); entered=dispatch_semaphore_create(0);
    ap_enqueue(l,paint(ap_gen,11),paint(ap_real,39),0.011,0,0,nil);
    CHECK(!dispatch_semaphore_wait(entered,dispatch_time(DISPATCH_TIME_NOW,3*NSEC_PER_SEC)));
    CHECK(dispatch_group_wait(ap_inflight,DISPATCH_TIME_NOW)); // blocked compositor, pair still owned
    id<MTLCommandBuffer> more=[queue commandBuffer]; [more commit]; [more waitUntilCompleted];
    CHECK(more.status==MTLCommandBufferStatusCompleted); // next game CB finished before drawable was released
    dispatch_semaphore_t drained=dispatch_semaphore_create(0);
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED,0),^{ ap_drain(); dispatch_semaphore_signal(drained); });
    CHECK(dispatch_semaphore_wait(drained,dispatch_time(DISPATCH_TIME_NOW,20*NSEC_PER_MSEC)));
    dispatch_semaphore_signal(release_surface);
    CHECK(!dispatch_semaphore_wait(drained,dispatch_time(DISPATCH_TIME_NOW,3*NSEC_PER_SEC)));
    CHECK(acquired==2 && displayed==2 && holds[0]==0 && holds[1]==0.011 && !atomic_load(&ap_misses));
    check_image(0,11); check_image(1,39); CHECK(ap_backpressure>0);
    CHECK(ap_intersect((struct ap_span){4, 16}, 9, 20) == 7);
    CHECK(ap_intersect((struct ap_span){4, 8}, 9, 20) == 0);
    CHECK(ap_intersect((struct ap_span){0, 0}, 9, 20) == 0);
    CHECK(ap_valid_queue_interval(100.0, 100.014));
    CHECK(!ap_valid_queue_interval(0.0, 100.014));
    CHECK(!ap_valid_queue_interval(100.0, 99.0));
    CHECK(!ap_valid_queue_interval(100.0, 161.0));
    if (ap_probe()) {
        u64 sum=0; for (unsigned i=0;i<AP_PHASES;++i) sum+=ap_overlap[i];
        CHECK(ap_overlap[AP_DRAWABLE_GEN] >= 10000000);
        CHECK(sum <= ap_backpressure);
        puts("PASS blocked caller wait is attributed to the drawable interval without double counting");
    }

    puts("PASS producer progresses during blocked drawable; one-pair bound; generated then paced real; exact BGRA");
    for (unsigned mask=1;mask<=3;mask++) {
        reset_probes(); failmask=mask;
        ap_enqueue(l,paint(ap_gen,50),paint(ap_real,61),0.01,0,0,nil); ap_drain();
        CHECK(acquired==2 && displayed==(mask==3?0:1));
        CHECK(atomic_load(&ap_misses)==(mask==3?2:1));
        if (displayed) { CHECK(holds[0]==0); check_image(0,mask==1?61:50); }
    }
    puts("PASS missing generated, real, or both surfaces; fallback pacing; releases slot");
    reset_probes(); probe_size=CGSizeMake(96,17);
    ap_enqueue(l,paint(ap_gen,17),paint(ap_real,18),0.01,0,0,nil); ap_drain();
    CHECK(acquired==2 && displayed==0 && atomic_load(&ap_misses)==2);
    reset_probes(); CHECK(ap_prepare(l)); CHECK(ap_real.width==96 && ap_gen.height==17);
    ap_enqueue(l,nil,paint(ap_real,43),0,0,0,nil); ap_finish();
    CHECK(acquired==1 && displayed==1 && holds[0]==0 && !atomic_load(&ap_misses)); check_image(0,43);
    puts("PASS resize drops stale size; rebuilt size, real-only fallback, shutdown drain and default rollback");
    return 0;
}}
MAIN
} | /usr/bin/clang -arch x86_64 -mmacosx-version-min=15.0 -O1 -fobjc-arc -Wno-unused-function \
    -x objective-c - -framework Metal -framework MetalFX -framework QuartzCore -framework Foundation -framework AppKit -o "$bin"
"$bin"
