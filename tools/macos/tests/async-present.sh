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
static unsigned acquired, displayed, failmask, block_index;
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
    if (release_surface && idx == block_index) {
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
- (void)presentDrawable:(FakeDrawable *)d atTime:(double)t { [self presentDrawable:d afterMinimumDuration:t]; }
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
    displayed=acquired=failmask=block_index=0; outputs[0]=outputs[1]=nil; holds[0]=holds[1]=-1;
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
    ap_enqueue(l,paint(ap_gen,11),paint(ap_real,39),0.011,0,0,nil,nil,nil);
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
        ap_enqueue(l,paint(ap_gen,50),paint(ap_real,61),0.01,0,0,nil,nil,nil); ap_drain();
        CHECK(acquired==2 && displayed==(mask==3?0:1));
        CHECK(atomic_load(&ap_misses)==(mask==3?2:1));
        if (displayed) { CHECK(holds[0]==0); check_image(0,mask==1?61:50); }
    }
    puts("PASS missing generated, real, or both surfaces; fallback pacing; releases slot");
    reset_probes(); probe_size=CGSizeMake(96,17);
    ap_enqueue(l,paint(ap_gen,17),paint(ap_real,18),0.01,0,0,nil,nil,nil); ap_drain();
    CHECK(acquired==2 && displayed==0 && atomic_load(&ap_misses)==2);
    reset_probes(); CHECK(ap_prepare(l)); CHECK(ap_real.width==96 && ap_gen.height==17);
    ap_enqueue(l,nil,paint(ap_real,43),0,0,0,nil,nil,nil); ap_finish();
    CHECK(acquired==1 && displayed==1 && holds[0]==0 && !atomic_load(&ap_misses)); check_image(0,43);
    puts("PASS resize drops stale size; rebuilt size, real-only fallback, shutdown drain and default rollback");
    if (adaptive_fg_on()) {
        // The optional producer is held on a real GPU event, on the main
        // producer queue AFTER real. Display must finish before we release it.
        reset_probes();
        id<MTLCommandBuffer> real=paint(ap_real,91);
        id<MTLSharedEvent> gate=[device newSharedEvent]; CHECK(gate);
        id<MTLCommandBuffer> late=[queue commandBuffer];
        [late encodeWaitForEvent:gate value:1];
        __block int retired=0;
        dispatch_semaphore_t gpu_ready=ap_commit_inserts(late, ^(id<MTLCommandBuffer> done){
            CHECK(done.status==MTLCommandBufferStatusCompleted); retired=1;
        });
        ap_enqueue(l,late,real,0,0,0,@[ap_gen],gpu_ready,nil);
        long hung=dispatch_group_wait(ap_inflight,dispatch_time(DISPATCH_TIME_NOW,NSEC_PER_SEC));
        CHECK(dispatch_group_wait(ap_optional_gpu,DISPATCH_TIME_NOW));
        dispatch_semaphore_t finished=dispatch_semaphore_create(0);
        dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED,0),^{ ap_finish(); dispatch_semaphore_signal(finished); });
        CHECK(dispatch_semaphore_wait(finished,dispatch_time(DISPATCH_TIME_NOW,10*NSEC_PER_MSEC)));
        gate.signaledValue=1;
        CHECK(!dispatch_semaphore_wait(finished,dispatch_time(DISPATCH_TIME_NOW,NSEC_PER_SEC)) && retired);
        CHECK(!hung && displayed==1 && acquired==1 && holds[0]==0); check_image(0,91);
        puts("PASS real displayed before late generated GPU producer; orderly shutdown waits for its callback");

        // A timely generated frame must still be displayed BEFORE real,
        // otherwise "drop every insert" would pass the delayed-GPU test.
        reset_probes();
        id<MTLCommandBuffer> g=paint(ap_gen,81); [g waitUntilCompleted];
        real=paint(ap_real,92); ap_adaptive_last_real=CACurrentMediaTime();
        ap_enqueue(l,g,real,0,0,0,@[ap_gen],nil,nil); ap_drain();
        CHECK(acquired==2 && displayed==2 && holds[0]>0 && holds[1]>holds[0]);
        check_image(0,81); check_image(1,92);
        puts("PASS timely Adaptive insert still displayed before real; exact BGRA");

        // An occupied optional surface must not block the reserved real
        // surface, even when the producer itself finished on time.
        reset_probes(); block_index=1; entered=dispatch_semaphore_create(0);
        release_surface=dispatch_semaphore_create(0);
        real=paint(ap_real,93); ap_adaptive_last_real=CACurrentMediaTime();
        ap_enqueue(l,g,real,0,0,0,@[ap_gen],nil,nil);
        long missed_spare=dispatch_semaphore_wait(entered,dispatch_time(DISPATCH_TIME_NOW,NSEC_PER_SEC));
        hung=dispatch_group_wait(ap_inflight,dispatch_time(DISPATCH_TIME_NOW,NSEC_PER_SEC));
        dispatch_semaphore_signal(release_surface);
        ap_finish(); // includes the speculative drawable lifetime, bounded to a single request
        CHECK(!missed_spare && !hung && acquired==2 && displayed==1 && holds[0]==0);
        check_image(0,93);
        puts("PASS stalled optional drawable dropped without blocking reserved real; shutdown drain");

    }
    if (x2_late_drop_requested()) {
        // Real producer committed first. The generated producer is stuck on
        // the SAME Metal queue; fake displayer only substitutes actual scanout.
        reset_probes();
        id<MTLCommandBuffer> real=paint(ap_real,101);
        id<MTLSharedEvent> gate=[device newSharedEvent]; CHECK(gate);
        id<MTLCommandBuffer> gen=[queue commandBuffer];
        [gen encodeWaitForEvent:gate value:1];
        dispatch_semaphore_t ready=ap_commit_inserts(gen,nil);
        WinMacX2Insert *x2 = [WinMacX2Insert new];
        ap_publish_x2_insert(x2,gen,ready,0);
        ap_enqueue(l,nil,real,0.014,0,0,nil,nil,x2);
        const long held=dispatch_group_wait(ap_inflight,dispatch_time(DISPATCH_TIME_NOW,NSEC_PER_SEC));
        CHECK(dispatch_group_wait(ap_optional_gpu,DISPATCH_TIME_NOW));
        gate.signaledValue=1;
        ap_finish();
        CHECK(!held && acquired==1 && displayed==1 && holds[0]==0 && atomic_load(&ap_misses)==1);
        check_image(0,101);
        puts("PASS stock X2: deadline drops delayed generator, exact real BGRA and no pacing hold");

        reset_probes();
        gen=paint(ap_gen,102); [gen waitUntilCompleted];
        real=paint(ap_real,103);
        x2 = [WinMacX2Insert new];
        ap_publish_x2_insert(x2,gen,nil,0);
        ap_enqueue(l,nil,real,0.014,0,0,nil,nil,x2); ap_drain();
        CHECK(acquired==2 && displayed==2 && holds[0]==0 && holds[1]==0.014);
        check_image(0,102); check_image(1,103);
        puts("PASS stock X2: complete insert before real, unchanged hold and exact BGRA both");

        reset_probes(); block_index=1;
        entered=dispatch_semaphore_create(0); release_surface=dispatch_semaphore_create(0);
        real=paint(ap_real,104);
        x2 = [WinMacX2Insert new];
        ap_publish_x2_insert(x2,gen,nil,0);
        ap_enqueue(l,nil,real,0.014,0,0,nil,nil,x2);
        const long no_spare=dispatch_semaphore_wait(entered,dispatch_time(DISPATCH_TIME_NOW,NSEC_PER_SEC));
        const long held_surface=dispatch_group_wait(ap_inflight,dispatch_time(DISPATCH_TIME_NOW,NSEC_PER_SEC));
        dispatch_semaphore_signal(release_surface);
        ap_finish();
        CHECK(!no_spare && !held_surface && acquired==2 && displayed==1 && holds[0]==0);
        check_image(0,104);
        puts("PASS stock X2: spare-drawable wait cannot gate the real frame");

        reset_probes(); failmask=1;
        real=paint(ap_real,105);
        x2 = [WinMacX2Insert new];
        ap_publish_x2_insert(x2,gen,nil,0);
        ap_enqueue(l,nil,real,0.014,0,0,nil,nil,x2); ap_drain();
        CHECK(acquired==1 && displayed==0 && atomic_load(&ap_misses)==2);
        puts("PASS stock X2: missing real surface never grants one to optional output");

        reset_probes(); real=paint(ap_real,106);
        x2 = [WinMacX2Insert new];
        ap_enqueue(l,nil,real,0.014,0,0,nil,nil,x2);
        // Host optional encoding has not yet published ANY command buffer.
        const long waiting_for_encode=dispatch_group_wait(ap_inflight,dispatch_time(DISPATCH_TIME_NOW,NSEC_PER_SEC));
        ap_publish_x2_insert(x2,gen,nil,0); ap_drain();
        CHECK(!waiting_for_encode && acquired==1 && displayed==1 && holds[0]==0);
        check_image(0,106);
        puts("PASS stock X2: optional CPU encoding can publish late without gating real output");

    }
    return 0;
}}
MAIN
} | /usr/bin/clang -arch x86_64 -mmacosx-version-min=15.0 -O1 -fobjc-arc -Wno-unused-function \
    -x objective-c - -framework Metal -framework MetalFX -framework QuartzCore -framework Foundation -framework AppKit -o "$bin"
"$bin"
