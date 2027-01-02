#import <AppKit/AppKit.h>
#import <AVFoundation/AVFoundation.h>
#import <CoreMedia/CoreMedia.h>
#import <QuartzCore/CAMetalLayer.h>
#import <CoreVideo/CVDisplayLink.h>
#include "PresentationClock.h"
#include "DisplayRateController.h"
#import <Metal/Metal.h>
#import <CoreVideo/CoreVideo.h>
#include <stdatomic.h>
#include "MediaSource.h"
static double hostSeconds(void){return CMTimeGetSeconds(CMClockGetTime(CMClockGetHostTimeClock()));}
// P2 bounded-stall guards. Compositor presented callbacks are not guaranteed
// while a window is occluded or the display link is throttled; waiting for a
// lost receipt forever used to leave a recovered generation unstarted with
// inflight=1 and timedWarmReceipts=0. Fail the generation in bounded time so
// the coordinator can retry or return a controlled failure.
static const double kG0WarmStallSeconds = 2.0;
static const double kG0ActiveStallSeconds = 3.0;
#include "DisplayTimeMap.inc"
#define StreamFeed NFPUnifiedAudioFeed
#include "UnifiedFeed.inc"
#define G0Frame NFPUnifiedFrame
#define UnifiedMetal NFPUnifiedMetalSurface
@interface G0Frame:NSObject
@property(nonatomic,strong) id bufferOwner;
@property(nonatomic) CMTime pts;
@property(nonatomic) int marker;
@property(nonatomic) BOOL flash;
@property(atomic) BOOL observed;
@property(nonatomic) BOOL full,ten;
@property(nonatomic) float kr,kg1,kg2,kb;
@property(nonatomic) CVMetalTextureRef y;
@property(nonatomic) CVMetalTextureRef uv;
@end
@implementation G0Frame
-(void)dealloc{if(_y)CFRelease(_y);if(_uv)CFRelease(_uv);}
@end

@interface UnifiedMetal:NSObject{
@public
    CAMetalLayer *layer;
    id<MTLDevice> device;
    id<MTLCommandQueue> commandQueue;
    id<MTLRenderPipelineState> pipeline;
    CVMetalTextureCacheRef cache;
    CVDisplayLinkRef link;
    dispatch_semaphore_t slots;
    _Atomic double phase,refreshPeriod,phaseAdjustment,leadTime,maxReceiptError,maxScheduleLate;
    _Atomic uint64_t submitted,late,zeroActive,missingDue,deadlineMiss,inflight,phaseSamples,displayChanges;
    _Atomic double playbackLimit, lastSubmittedPTS, lastPresentedSource, phaseError;
    _Atomic unsigned cadenceVotes;
    _Atomic uint64_t phaseObservations;
    _Atomic uint64_t timedWarmReceipts,calibrationChanges,clockFallback,warmAttempts;
    _Atomic int pipelineFrames;
    NSLock *calibrationLock;
    int candidateFrames,candidateVotes;
    double audioOffset;
    BOOL printFrames, markers;
    CGDirectDisplayID screenID;
    NSThread *renderThread;
    dispatch_semaphore_t linkReady,linkEnded;
    AVSampleBufferRenderSynchronizer *sync;
    G0TimeMap *clockMap;
    MediaSource *source;
    NSCondition *condition;
    NSMutableArray<G0Frame*> *pending;
    G0Frame *last;
    _Atomic BOOL stopDecode,stopRender,armed,failed,eof;
    _Atomic uint64_t decoded,dropped,positive,zeros,ticks,queuePeak;
    _Atomic double latestEnd,lastTarget,lastVisible;
    MediaSourceStats stats;
    double period;
    double presentationOffset;
    double startHost;
    double startMedia;
}
-(BOOL)configure:(NSView*)view fps:(double)fps;
-(BOOL)prepareTexture:(G0Frame*)f;
-(void)renderLoop;
-(BOOL)submit:(G0Frame*)f desired:(double)desired target:(double)target active:(BOOL)active;
-(void)decodeWithGroup:(dispatch_group_t)group;
-(void)shutdownRender;
@end
static int marker(CVPixelBufferRef pixel,BOOL *flash){
    if(!pixel||CVPixelBufferGetPlaneCount(pixel)<2)return -1;
    if(CVPixelBufferLockBaseAddress(pixel,kCVPixelBufferLock_ReadOnly)!=kCVReturnSuccess)return -1;
    int code=-1;const uint8_t*bytes=CVPixelBufferGetBaseAddressOfPlane(pixel,0);
    size_t w=CVPixelBufferGetWidthOfPlane(pixel,0),h=CVPixelBufferGetHeightOfPlane(pixel,0),stride=CVPixelBufferGetBytesPerRowOfPlane(pixel,0);
    if(!bytes||w<320||h<180)goto done;
    double l[10]={0};
    for(int j=0;j<10;j++){int n=0,v=0;for(int y=20;y<80;y+=5)for(int x=j*32+6;x<j*32+26;x+=4){v+=bytes[(size_t)y*h/180*stride+(size_t)x*w/320];n++;}l[j]=(double)v/n;}
    if(l[1]-l[0]<55)goto done;
    code=0;double t=(l[0]+l[1])/2;for(int j=0;j<8;j++)if(l[j+2]>t)code|=1<<j;
    int n=0,v=0;for(int y=120;y<170;y+=10)for(int x=40;x<280;x+=40){v+=bytes[(size_t)y*h/180*stride+(size_t)x*w/320];n++;}*flash=v/n>150;
done:CVPixelBufferUnlockBaseAddress(pixel,kCVPixelBufferLock_ReadOnly);return code;
}


static CVReturn displayTick(CVDisplayLinkRef link,const CVTimeStamp *now,const CVTimeStamp *output,CVOptionFlags flags,CVOptionFlags *out,void *ctx){
    UnifiedMetal *v=(__bridge UnifiedMetal*)ctx;
    if (output->flags & kCVTimeStampHostTimeValid) atomic_store(&v->phase, (double)output->hostTime/CVGetHostClockFrequency());
    if ((output->flags & kCVTimeStampVideoRefreshPeriodValid) && output->videoTimeScale>0 && output->videoRefreshPeriod>0){
        double interval=(double)output->videoRefreshPeriod/output->videoTimeScale;
        if(interval>=.004 && interval<=.05) atomic_store(&v->refreshPeriod,interval);
    }
    return kCVReturnSuccess;
}
@implementation UnifiedMetal
-(BOOL)configure:(NSView*)view fps:(double)fps{
    device=MTLCreateSystemDefaultDevice();if(!device)return NO;
    commandQueue=[device newCommandQueue];layer=[CAMetalLayer layer];
    layer.device=device;layer.pixelFormat=MTLPixelFormatBGRA8Unorm;layer.framebufferOnly=YES;layer.displaySyncEnabled=YES;layer.maximumDrawableCount=3;
    layer.drawableSize=CGSizeMake(view.bounds.size.width*view.window.backingScaleFactor,view.bounds.size.height*view.window.backingScaleFactor);
    view.wantsLayer=YES;view.layer=layer;
    NSString*shader=@"#include <metal_stdlib>\nusing namespace metal; struct V{float4 p[[position]];float2 uv;}; vertex V vert(uint i[[vertex_id]]){float2 p[3]={float2(-1,-1),float2(3,-1),float2(-1,3)};V o;o.p=float4(p[i],0,1);o.uv=float2((p[i].x+1)/2,(1-p[i].y)/2);return o;} fragment float4 frag(V v[[stage_in]],texture2d<float> y[[texture(0)]],texture2d<float> uv[[texture(1)]],constant float2 &range[[buffer(0)]],constant float4 &coef[[buffer(1)]]){constexpr sampler s(filter::linear);float l=y.sample(s,v.uv).r;float2 c=uv.sample(s,v.uv).rg;float peak=range.y>0.5?65535.0/64.0:255.0;float center=range.y>0.5?512.0:128.0;c-=float2(center/peak);if(range.x<0.5){float black=range.y>0.5?64.0:16.0;float yr=range.y>0.5?876.0:219.0;float cr=range.y>0.5?896.0:224.0;l=(l-black/peak)*peak/yr;c*=peak/cr;}return float4(clamp(float3(l+coef.x*c.y,l-coef.y*c.x-coef.z*c.y,l+coef.w*c.x),0.,1.),1.);} ";
    NSError*error=nil;id<MTLLibrary>library=[device newLibraryWithSource:shader options:nil error:&error];
    if(!library){fprintf(stderr,"shader %s\n",error.localizedDescription.UTF8String);return NO;}
    MTLRenderPipelineDescriptor*d=[MTLRenderPipelineDescriptor new];d.vertexFunction=[library newFunctionWithName:@"vert"];d.fragmentFunction=[library newFunctionWithName:@"frag"];d.colorAttachments[0].pixelFormat=layer.pixelFormat;
    pipeline=[device newRenderPipelineStateWithDescriptor:d error:&error];
    if(!pipeline||CVMetalTextureCacheCreate(kCFAllocatorDefault,NULL,device,NULL,&cache)!=kCVReturnSuccess)return NO;
    condition=[NSCondition new];pending=[NSMutableArray new];period=1/fps;
    atomic_store(&refreshPeriod,period);atomic_store(&leadTime,.085);
    atomic_store(&playbackLimit,INFINITY);atomic_store(&lastSubmittedPTS,-INFINITY);atomic_store(&lastPresentedSource,-INFINITY);
    printFrames=getenv("NFP_G0_FRAME_LOG")!=NULL;markers=getenv("NFP_G0_MARKERS")!=NULL;
    screenID=[view.window.screen.deviceDescription[@"NSScreenNumber"] unsignedIntValue];
    CVReturn linkStatus=screenID?CVDisplayLinkCreateWithCGDisplay(screenID,&link):kCVReturnInvalidDisplay;
    if(linkStatus!=kCVReturnSuccess){fprintf(stderr,"DISPLAY_LINK_CREATE id=%u code=%d\n",screenID,linkStatus);return NO;}
    CVDisplayLinkSetOutputCallback(link,displayTick,(__bridge void*)self);
    CVReturn started=CVDisplayLinkStart(link);
    if(started!=kCVReturnSuccess){fprintf(stderr,"DISPLAY_LINK_START id=%u code=%d\n",screenID,started);return NO;}
    slots=dispatch_semaphore_create(3);calibrationLock=[NSLock new];
    linkReady=dispatch_semaphore_create(0);linkEnded=dispatch_semaphore_create(0);
    renderThread=[[NSThread alloc]initWithBlock:^{[self renderLoop];}];
    renderThread.qualityOfService=NSQualityOfServiceUserInteractive;[renderThread start];
    return dispatch_semaphore_wait(linkReady,dispatch_time(DISPATCH_TIME_NOW,2*NSEC_PER_SEC))==0;
}
-(void)decodeWithGroup:(dispatch_group_t)group{
    dispatch_queue_t q=dispatch_queue_create("g0.video.decode.ahead",dispatch_queue_attr_make_with_qos_class(DISPATCH_QUEUE_SERIAL,QOS_CLASS_USER_INITIATED,0));
    dispatch_group_async(group,q,^{
        while(!atomic_load(&self->stopDecode)){
            @autoreleasepool{
                [self->condition lock];
                if(self->pending.count>=16){[self->condition waitUntilDate:[NSDate dateWithTimeIntervalSinceNow:.02]];[self->condition unlock];continue;}
                [self->condition unlock];
                CMSampleBufferRef sample=NULL;int rc=MediaSourceNext(self->source,&sample);
                if(rc<0){fprintf(stderr,"METAL_DECODE %s\n",MediaSourceError(self->source));atomic_store(&self->failed,YES);break;}
                if(!rc){atomic_store(&self->eof,YES);break;}
                G0Frame*f=[G0Frame new];f.bufferOwner=CFBridgingRelease(sample);f.pts=CMSampleBufferGetPresentationTimeStamp(sample);
                f.marker=-1;f.flash=NO;
                if(self->markers){BOOL flash=NO;f.marker=marker(CMSampleBufferGetImageBuffer(sample),&flash);f.flash=flash;}
                if(![self prepareTexture:f]){atomic_store(&self->failed,YES);break;}
                [self->condition lock];[self->pending addObject:f];NSUInteger n=self->pending.count;[self->condition unlock];
                uint64_t prior=atomic_load(&self->queuePeak);while(n>prior&&!atomic_compare_exchange_weak(&self->queuePeak,&prior,n)){}
                atomic_fetch_add(&self->decoded,1);atomic_store(&self->latestEnd,CMTimeGetSeconds(f.pts));
                @synchronized(self){self->stats=MediaSourceGetStats(self->source);}
            }
        }
    });
}
-(BOOL)prepareTexture:(G0Frame*)f{
    CVPixelBufferRef pixel=CMSampleBufferGetImageBuffer((__bridge CMSampleBufferRef)f.bufferOwner);
    if(!pixel)return NO;
    OSType fmt=CVPixelBufferGetPixelFormatType(pixel);
    BOOL ten=fmt==kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange||fmt==kCVPixelFormatType_420YpCbCr10BiPlanarFullRange||
             fmt==kCVPixelFormatType_422YpCbCr10BiPlanarVideoRange||fmt==kCVPixelFormatType_422YpCbCr10BiPlanarFullRange||
             fmt==kCVPixelFormatType_444YpCbCr10BiPlanarVideoRange||fmt==kCVPixelFormatType_444YpCbCr10BiPlanarFullRange;
    BOOL full=fmt==kCVPixelFormatType_420YpCbCr8BiPlanarFullRange||fmt==kCVPixelFormatType_420YpCbCr10BiPlanarFullRange||
              fmt==kCVPixelFormatType_422YpCbCr10BiPlanarFullRange||fmt==kCVPixelFormatType_444YpCbCr10BiPlanarFullRange;
    CFTypeRef transfer=CVBufferCopyAttachment(pixel,kCVImageBufferTransferFunctionKey,NULL);
    BOOL hdr=transfer&&(CFEqual(transfer,kCVImageBufferTransferFunction_SMPTE_ST_2084_PQ)||CFEqual(transfer,kCVImageBufferTransferFunction_ITU_R_2100_HLG));
    if(transfer)CFRelease(transfer);
    if(hdr||(!ten&&fmt!=kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange&&fmt!=kCVPixelFormatType_420YpCbCr8BiPlanarFullRange))return NO;
    CVMetalTextureRef y=NULL,uv=NULL;
    CVReturn r=CVMetalTextureCacheCreateTextureFromImage(kCFAllocatorDefault,cache,pixel,NULL,ten?MTLPixelFormatR16Unorm:MTLPixelFormatR8Unorm,CVPixelBufferGetWidthOfPlane(pixel,0),CVPixelBufferGetHeightOfPlane(pixel,0),0,&y);
    if(!r)r=CVMetalTextureCacheCreateTextureFromImage(kCFAllocatorDefault,cache,pixel,NULL,ten?MTLPixelFormatRG16Unorm:MTLPixelFormatRG8Unorm,CVPixelBufferGetWidthOfPlane(pixel,1),CVPixelBufferGetHeightOfPlane(pixel,1),1,&uv);
    if(r||!y||!uv){if(y)CFRelease(y);if(uv)CFRelease(uv);return NO;}
    f.y=y;f.uv=uv;f.full=full;f.ten=ten;
    f.kr=1.5748;f.kg1=.1873;f.kg2=.4681;f.kb=1.8556;
    CFTypeRef matrix=CVBufferCopyAttachment(pixel,kCVImageBufferYCbCrMatrixKey,NULL);
    if(matrix&&CFEqual(matrix,kCVImageBufferYCbCrMatrix_ITU_R_601_4)){f.kr=1.402;f.kg1=.344136;f.kg2=.714136;f.kb=1.772;}
    else if(matrix&&CFEqual(matrix,kCVImageBufferYCbCrMatrix_ITU_R_2020)){f.kr=1.4746;f.kg1=.16455;f.kg2=.57135;f.kb=1.8814;}
    if(matrix)CFRelease(matrix);
    return YES;
}
static void maximum(_Atomic double *field,double value){
    double old=atomic_load(field);while(value>old&&!atomic_compare_exchange_weak(field,&old,value)){}
}
-(BOOL)submit:(G0Frame*)f desired:(double)desired target:(double)target active:(BOOL)active{
    id<CAMetalDrawable> drawable=[layer nextDrawable];
    id<MTLCommandBuffer> cb=[commandQueue commandBuffer];
    if(!drawable||!cb){dispatch_semaphore_signal(slots);return NO;}
    MTLRenderPassDescriptor*pass=[MTLRenderPassDescriptor renderPassDescriptor];pass.colorAttachments[0].texture=drawable.texture;
    pass.colorAttachments[0].loadAction=active?MTLLoadActionDontCare:MTLLoadActionClear;
    if(!active){double shade=(atomic_fetch_add(&warmAttempts,1)%2)? .025:.075;pass.colorAttachments[0].clearColor=MTLClearColorMake(shade,shade,shade,1);}
    pass.colorAttachments[0].storeAction=MTLStoreActionStore;
    id<MTLRenderCommandEncoder>enc=[cb renderCommandEncoderWithDescriptor:pass];
    if(!enc){dispatch_semaphore_signal(slots);return NO;}
    if(active){
        [enc setRenderPipelineState:pipeline];[enc setFragmentTexture:CVMetalTextureGetTexture(f.y) atIndex:0];[enc setFragmentTexture:CVMetalTextureGetTexture(f.uv) atIndex:1];
        float range[2]={f.full?1:0,f.ten?1:0},coeff[4]={f.kr,f.kg1,f.kg2,f.kb};
        [enc setFragmentBytes:range length:sizeof(range) atIndex:0];[enc setFragmentBytes:coeff length:sizeof(coeff) atIndex:1];
        [enc drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3];
    }[enc endEncoding];
    double interval=atomic_load(&refreshPeriod);
    BOOL timed=active||atomic_load(&lastVisible)>0;
    BOOL calibrationEligible=active||!atomic_load(&armed);
    int pipelineDelay=atomic_load(&pipelineFrames);
    double scheduledRefresh=target-pipelineDelay*interval;
    double request=g0SubmissionTime(scheduledRefresh,interval),now=hostSeconds();
    if(active){
        atomic_fetch_add(&submitted,1);
        atomic_store(&lastSubmittedPTS,CMTimeGetSeconds(f.pts));
        if(now>request){atomic_fetch_add(&late,1);maximum(&maxScheduleLate,(now-request)*1000);}
    }
    atomic_fetch_add(&inflight,1);
    [drawable addPresentedHandler:^(id<MTLDrawable>d){
        double actual=d.presentedTime;
        if(actual<=0){atomic_fetch_add(&self->zeros,1);if(active)atomic_fetch_add(&self->zeroActive,1);}
        else{
            atomic_store(&self->lastVisible,actual);
            double p=atomic_load(&self->phase),r=atomic_load(&self->refreshPeriod);
            double old=atomic_load(&self->phaseAdjustment);
            double fitted=g0PhaseCorrection(old,actual,p,r);
            atomic_compare_exchange_strong(&self->phaseAdjustment,&old,fitted);
            atomic_fetch_add(&self->phaseSamples,1);
            if(timed&&calibrationEligible&&request>now+.001){
                // Separate stable compositor pipeline latency from refresh
                // phase. Require repeated integer-refresh observations; a
                // single late presentation cannot shift the master clock.
                double observed=(actual-scheduledRefresh)/interval;
                int frames=(int)llround(observed);
                if(frames>=0&&frames<=2&&fabs(observed-frames)<.35){
                    [self->calibrationLock lock];
                    if(frames==self->candidateFrames)self->candidateVotes++;
                    else{self->candidateFrames=frames;self->candidateVotes=1;}
                    if(self->candidateVotes>=3&&frames!=atomic_load(&self->pipelineFrames)){
                        atomic_store(&self->pipelineFrames,frames);atomic_fetch_add(&self->calibrationChanges,1);
                    }
                    [self->calibrationLock unlock];
                    if(!active)atomic_fetch_add(&self->timedWarmReceipts,1);
                }
            }
            if(active){
                f.observed=YES;atomic_fetch_add(&self->positive,1);
                // Last source frame confirmed presented to the compositor;
                // used as the safest lower bound when a generation fails.
                // Stored on the NORMALIZED session timeline (f.pts = source
                // ticks - shared demux origin), identical to METAL_FRAME.
                // Absolute source time is normalized + origin; recovery
                // converts once with the failing generation's own origin.
                atomic_store(&self->lastPresentedSource,CMTimeGetSeconds(f.pts));
                double error=actual-desired;maximum(&self->maxReceiptError,fabs(error)*1000);
                if(fabs(error)>.005)atomic_fetch_add(&self->deadlineMiss,1);
                double lead=atomic_load(&self->leadTime);
                if(actual>target+r*.55)atomic_store(&self->leadTime,fmin(.12,lead+.004));
                else atomic_store(&self->leadTime,fmax(.070,lead-.00008));
            }
        }
        if(active&&self->printFrames){
            printf("METAL_FRAME %d %d %.9f %.9f %.9f %.9f\n",f.marker,f.flash,CMTimeGetSeconds(f.pts),target,actual,hostSeconds());
            printf("DYNAMIC_FRAME %.9f %.9f %.9f %.9f %.9f %.9f %d\n",CMTimeGetSeconds(f.pts),desired,target,request,now,actual,pipelineDelay);fflush(stdout);
        }
        atomic_fetch_sub(&self->inflight,1);dispatch_semaphore_signal(self->slots);
    }];
    [cb addCompletedHandler:^(id<MTLCommandBuffer>buffer){(void)f;if(buffer.status==MTLCommandBufferStatusError)atomic_store(&self->failed,YES);}];
    if(timed){[cb presentDrawable:drawable atTime:fmax(now,request)];}else{[cb presentDrawable:drawable];}
    [cb commit];return YES;
}
-(void)renderLoop{
    @autoreleasepool{
        dispatch_semaphore_signal(linkReady);
        double lastTargetTime=-INFINITY,lastPrerollTarget=-INFINITY,priorPTS=NAN;
        double lastProgressHost=hostSeconds(),lastActiveProgressHost=lastProgressHost;
        uint64_t lastWarmReceipts=atomic_load(&timedWarmReceipts),lastInflight=atomic_load(&inflight);
        // Warm-up progress is measured ONLY by confirmed timed receipts. A
        // zero presentedTime receipt (occluded window) still drains inflight
        // and cycles drawables, so inflight changes are not progress; without
        // this bound the warm loop would submit forever and only fail on the
        // 20 s session-prepare timeout.
        double lastWarmReceiptHost=lastProgressHost;
        uint64_t lastPositive=atomic_load(&positive);
        BOOL wasActive=NO;
        while(!atomic_load(&stopRender)){
            @autoreleasepool{
                if(atomic_load(&failed))break;
                [condition lock];G0Frame*f=pending.firstObject;[condition unlock];
                if(!f){usleep(1000);continue;}
                BOOL active=atomic_load(&armed);double now=hostSeconds();
                double p=atomic_load(&phase),r=atomic_load(&refreshPeriod);
                if(!isfinite(p)||p<=0||!isfinite(r)||r<=0){usleep(1000);continue;}
                double desired=now+.04;
                double pts=CMTimeGetSeconds(f.pts);
                if(active){
                    // The active stall clock starts when this generation is
                    // armed. Warm-up time before arming must not count toward
                    // the active presentation budget: a slow warm start used
                    // to fail on the very first active iteration.
                    if(!wasActive){wasActive=YES;lastPositive=atomic_load(&positive);lastActiveProgressHost=now;}
                    uint64_t pos=atomic_load(&positive);
                    if(pos!=lastPositive){lastPositive=pos;lastActiveProgressHost=now;}
                    else if(atomic_load(&armed)&&now-fmax(lastActiveProgressHost,startHost)>kG0ActiveStallSeconds&&
                            sync.rate>0&&!atomic_load(&eof)){
                        fprintf(stderr,"METAL_ACTIVE_STALL positive=%llu inflight=%llu decoded=%llu elapsed=%.3f rate=%.3f\n",
                                (unsigned long long)pos,(unsigned long long)atomic_load(&inflight),
                                (unsigned long long)atomic_load(&decoded),now-lastActiveProgressHost,sync.rate);
                        atomic_store(&failed,YES);break;
                    }
                    if(pts>=atomic_load(&playbackLimit)){usleep(2000);continue;}
                    // Until the scheduled start, the timebase is deliberately paused.
                    // Use its confirmed future anchor; sample the real audio timebase
                    // on every subsequent frame.
                    double mappedPTS=[clockMap outputForSource:pts];
                    desired=startHost+mappedPTS-startMedia+audioOffset+presentationOffset;
                    if(now>startHost+.04&&sync.rate>0){
                        CMTime mappedTime=CMTimeMakeWithSeconds(mappedPTS,1000000000);
                        CMTime host=CMSyncConvertTime(mappedTime,sync.timebase,CMClockGetHostTimeClock());
                        double mapped=CMTimeGetSeconds(host);
                        double mediaNow=CMTimeGetSeconds(sync.currentTime);
                        double rate=sync.rate;
                        if(isfinite(mapped)&&isfinite(mediaNow)&&rate>0&&fabs((mapped-now)-(mappedPTS-mediaNow)/rate)<.2)
                            desired=mapped+audioOffset+presentationOffset;
                        else {
                            atomic_fetch_add(&clockFallback,1);
                            if(now>startHost+.3){atomic_store(&failed,YES);break;}
                        }
                    }else if(now>startHost+.35&&!atomic_load(&eof)&&sync.rate<=0){
                        // The audio timebase stopped advancing while this
                        // generation is armed (for example the audio worker
                        // failed). Without this bound the fixed-anchor fallback
                        // below would treat every remaining frame as overdue
                        // and fast-forward to EOF instead of recovering at the
                        // last confirmed presentation position.
                        fprintf(stderr,"METAL_CLOCK_LOST startHost=%.3f now=%.3f decoded=%llu positive=%llu\n",
                                startHost,now,(unsigned long long)atomic_load(&decoded),(unsigned long long)atomic_load(&positive));
                        atomic_store(&failed,YES);break;
                    }
                    if(desired-now>atomic_load(&leadTime)){
                        // Keep the compositor primed through the future audio
                        // start anchor. A long idle gap caused the first timed
                        // source drawable to return a zero receipt.
                        if(now<startHost-.10&&now+.035>lastPrerollTarget+.030&&
                            !dispatch_semaphore_wait(slots,DISPATCH_TIME_NOW)){
                            double warm=g0NearestRefresh(now+.035,p,r,atomic_load(&phaseAdjustment));
                            if(warm>=lastPrerollTarget+.030&&warm<startHost-.05){
                                lastPrerollTarget=warm;
                                if(![self submit:f desired:warm target:warm active:NO]){atomic_store(&failed,YES);break;}
                            }else dispatch_semaphore_signal(slots);
                        }
                        usleep(1000);continue;
                    }
                }else{
                    wasActive=NO;
                    uint64_t wr=atomic_load(&timedWarmReceipts),inf=atomic_load(&inflight);
                    if(wr!=lastWarmReceipts){lastWarmReceipts=wr;lastWarmReceiptHost=now;}
                    lastInflight=inf;
                    if(wr<6&&now-lastWarmReceiptHost>kG0WarmStallSeconds){
                        fprintf(stderr,"METAL_WARM_STALL receipts=%llu inflight=%llu decoded=%llu elapsed=%.3f\n",
                                (unsigned long long)wr,(unsigned long long)inf,
                                (unsigned long long)atomic_load(&decoded),now-lastWarmReceiptHost);
                        atomic_store(&failed,YES);break;
                    }
                    if(wr>=6||inf>0){usleep(1000);continue;}
                }
                double target=g0NearestRefresh(desired,p,r,atomic_load(&phaseAdjustment));
                if(!isfinite(target)){usleep(1000);continue;}
                if(active&&target<=lastTargetTime+r*.2){
                    // A second source frame mapped to one already assigned refresh.
                    // Count it explicitly; never silently overwrite a queued frame.
                    [condition lock];if(pending.firstObject==f){[pending removeObjectAtIndex:0];[condition signal];}[condition unlock];
                    atomic_fetch_add(&dropped,1);continue;
                }
                if(dispatch_semaphore_wait(slots,dispatch_time(DISPATCH_TIME_NOW,3*NSEC_PER_MSEC)))continue;
                atomic_fetch_add(&ticks,1);
                if(active){
                    [condition lock];
                    if(pending.firstObject!=f){[condition unlock];dispatch_semaphore_signal(slots);continue;}
                    [pending removeObjectAtIndex:0];[condition signal];[condition unlock];
                    if(isfinite(priorPTS)){
                        unsigned votes=atomic_load(&cadenceVotes);
                        if(g0RefreshCompatible(pts-priorPTS,r))votes=votes<20?votes+1:20;
                        else votes=votes>3?votes-3:0;
                        atomic_store(&cadenceVotes,votes);
                    }
                    priorPTS=pts;
                    atomic_store(&phaseError,desired-target);
                    atomic_fetch_add(&phaseObservations,1);
                    lastTargetTime=target;
                }else{last=f;}
                if(![self submit:f desired:desired target:target active:active]){atomic_store(&failed,YES);break;}
            }
        }
        dispatch_semaphore_signal(linkEnded);
    }
}
-(void)shutdownRender{
    atomic_store(&stopRender,YES);
    dispatch_semaphore_wait(linkEnded,dispatch_time(DISPATCH_TIME_NOW,3*NSEC_PER_SEC));
    if(link) CVDisplayLinkStop(link);
}
-(void)dealloc{if(link){CVDisplayLinkStop(link);CVDisplayLinkRelease(link);}if(cache)CFRelease(cache);}
@end


@interface NFPUnifiedSession:NSObject{
@public
    UnifiedMetal *video;
    StreamFeed *audio;
    AVSampleBufferRenderSynchronizer *sync;
    AVSampleBufferAudioRenderer *renderer;
    G0TimeMap *clockMap;
    dispatch_queue_t management;
    dispatch_group_t feeds;
    _Atomic BOOL cancelled,prepared,openFailed,started,cleaned;
    // Timeline axes for one generation (see also MediaSourceSession.m):
    //   origin           shared demux origin in source seconds; may be
    //                    negative, zero or positive; video and audio workers
    //                    must agree or the session fails to open.
    //   sourceStart      ABSOLUTE source time requested for this generation
    //                    (initial start, precise seek target or recovery).
    //                    This is the axis of every public entry/exit value
    //                    and of the GENERATION_/IPC_OPEN source= logs.
    //   normalizedStart  sourceStart - origin, the only axis carried by
    //                    decoded sample buffers, METAL_FRAME and
    //                    video->lastPresentedSource.
    // Absolute source time = normalized time + origin, applied exactly once.
    double origin,sourceStart,normalizedStart,prepareStarted;
    double audioOffset,videoOffset;
    double lastRateControl,requestedRate,minimumRate,maximumRate;
    uint64_t rateChanges;
    BOOL rateEnabled;
    NSString*path;
    NSString*runtimeRoot;
    int track;
    BOOL preferHardware;
}
-(BOOL)configureView:(NSView*)view;
-(void)prepare;
-(int)poll:(double*)sourceTime presented:(uint64_t*)presented hardware:(uint64_t*)hardware dropped:(uint64_t*)dropped;
-(double)stop;
-(void)afterStop:(dispatch_block_t)completion;
@end
static int interruptSession(void*opaque){NFPUnifiedSession*s=(__bridge NFPUnifiedSession*)opaque;return atomic_load(&s->cancelled);}
@implementation NFPUnifiedSession
-(BOOL)configureView:(NSView*)view{
    if(!view.window||!view.window.screen){fprintf(stderr,"VIEW_SCREEN_MISSING\n");return NO;}
    video=[UnifiedMetal new];sync=[AVSampleBufferRenderSynchronizer new];
    renderer=[AVSampleBufferAudioRenderer new];sync.delaysRateChangeUntilHasSufficientMediaData=YES;
    rateEnabled=view.window.screen.maximumFramesPerSecond<=75&&getenv("NFP_G0_NO_RATE_STEERING")==NULL;
    clockMap=[G0TimeMap new];video->clockMap=clockMap;
    requestedRate=minimumRate=maximumRate=1;
    [sync addRenderer:renderer];[sync setRate:0 time:kCMTimeZero];video->sync=sync;
    video->presentationOffset=videoOffset;video->audioOffset=audioOffset;
    return [video configure:view fps:view.window.screen.maximumFramesPerSecond];
}
-(void)prepare{
    prepareStarted=hostSeconds();
    management=dispatch_queue_create("nfp.unified.lifecycle",DISPATCH_QUEUE_SERIAL);
    dispatch_async(management,^{
        @autoreleasepool{
            if(atomic_load(&self->cancelled))return;
            self->video->source=MediaSourceOpenAtAbsoluteCancelableRuntime(self->runtimeRoot.fileSystemRepresentation,self->path.fileSystemRepresentation,YES,0,self->preferHardware,self->sourceStart,interruptSession,(__bridge void*)self);
            self->audio=[StreamFeed new];
            self->audio->source=MediaSourceOpenAtAbsoluteCancelableRuntime(self->runtimeRoot.fileSystemRepresentation,self->path.fileSystemRepresentation,NO,self->track,NO,self->sourceStart,interruptSession,(__bridge void*)self);
            if(!self->video->source||!self->audio->source){atomic_store(&self->openFailed,YES);return;}
            self->origin=MediaSourceGetStats(self->video->source).origin;
            if(fabs(self->origin-MediaSourceGetStats(self->audio->source).origin)>.000000001){atomic_store(&self->openFailed,YES);return;}
            self->normalizedStart=self->sourceStart-self->origin;
            if(self->normalizedStart<0||atomic_load(&self->cancelled)){atomic_store(&self->openFailed,YES);return;}
            [self->sync setRate:0 time:CMTimeMakeWithSeconds(self->normalizedStart,1000000000)];
            self->audio->sync=self->sync;self->audio->renderer=self->renderer;self->audio->clockMap=self->clockMap;self->audio->video=NO;self->audio->maxAhead=1.2;self->audio->outputOffset=self->audioOffset;
            atomic_store(&self->audio->latestEnd,self->normalizedStart);
            self->feeds=dispatch_group_create();
            [self->video decodeWithGroup:self->feeds];[self->audio startWithGroup:self->feeds];
            atomic_store(&self->prepared,YES);
        }
    });
}
-(int)poll:(double*)sourceTime presented:(uint64_t*)presented hardware:(uint64_t*)hardware dropped:(uint64_t*)dropped{
    if(atomic_load(&cancelled)||atomic_load(&openFailed))return -1;
    *sourceTime=sourceStart;*presented=atomic_load(&video->positive);*dropped=atomic_load(&video->dropped);
    @synchronized(video){*hardware=video->stats.hardwareFrames;}
    if(!atomic_load(&prepared)){
        if(hostSeconds()-prepareStarted>20)return -1;return 1;
    }
    if(atomic_load(&video->failed)||atomic_load(&audio->failed)||renderer.status==AVQueuedSampleBufferRenderingStatusFailed)return -1;
    if(!atomic_load(&started)){
        BOOL vready=atomic_load(&video->latestEnd)>normalizedStart+.30||(atomic_load(&video->eof)&&atomic_load(&video->decoded)>0);
        BOOL aready=atomic_load(&audio->latestEnd)>normalizedStart+.30||(atomic_load(&audio->eof)&&atomic_load(&audio->enqueued)>0);
        double phase=atomic_load(&video->lastVisible);
        if(!vready||!aready||phase<=0||atomic_load(&video->timedWarmReceipts)<6){if(hostSeconds()-prepareStarted>20)return -1;return 1;}
        double interval=atomic_load(&video->refreshPeriod);
        double startHost=phase+ceil((hostSeconds()+.40+audioOffset-phase)/interval)*interval-audioOffset;
        [sync setRate:1 time:CMTimeMakeWithSeconds(normalizedStart,1000000000) atHostTime:CMTimeMakeWithSeconds(startHost,1000000000)];
        video->startHost=startHost;video->startMedia=normalizedStart;atomic_store(&video->armed,YES);atomic_store(&started,YES);
        return 2;
    }
    double host=hostSeconds();
    if(rateEnabled&&host>video->startHost+.35&&host-lastRateControl>=.5){
        lastRateControl=host;
        double phaseError=atomic_load(&video->phaseError);
        double sourceNow=[clockMap sourceForOutput:CMTimeGetSeconds(sync.currentTime)];
        double sampleSource=atomic_load(&video->lastSubmittedPTS);
        double nextSource=atomic_load(&audio->latestSourceEnd);
        // Predict accumulated affine shift until the next unqueued audio
        // packet. Do not chase the correction still in the renderer queue.
        double predicted=phaseError;
        if(isfinite(sampleSource)&&nextSource>sampleSource)
            predicted+=([clockMap outputForSource:nextSource]-[clockMap outputForSource:sampleSource])-(nextSource-sampleSource);
        double rate=atomic_load(&video->cadenceVotes)>=9?g0ClockRate(predicted):1;
        if(fabs(rate-requestedRate)>.00015){
            requestedRate=rate;minimumRate=fmin(minimumRate,rate);maximumRate=fmax(maximumRate,rate);rateChanges++;
            [clockMap requestSpeed:rate];
            if(video->printFrames){printf("RATE_CONTROL %.9f media=%.9f errorMs=%.6f predictedMs=%.6f requested=%.9f votes=%u\n",host,sourceNow,phaseError*1000,predicted*1000,rate,atomic_load(&video->cadenceVotes));fflush(stdout);}
        }
    }
    *sourceTime=fmax(sourceStart,[clockMap sourceForOutput:CMTimeGetSeconds(sync.currentTime)]+origin);
    if(atomic_load(&video->eof)&&[clockMap sourceForOutput:CMTimeGetSeconds(sync.currentTime)]>atomic_load(&video->latestEnd)+.05)return 3;
    return 2;
}
-(double)stop{
    double position=sourceStart;
    if(atomic_load(&prepared)&&atomic_load(&started))position=fmax(sourceStart,[clockMap sourceForOutput:CMTimeGetSeconds(sync.currentTime)]+origin);
    if(atomic_exchange(&cancelled,YES))return position;
    [sync setRate:0 time:kCMTimeInvalid];renderer.muted=YES;atomic_store(&video->armed,NO);
    if(!management)management=dispatch_queue_create("nfp.unified.lifecycle",DISPATCH_QUEUE_SERIAL);
    dispatch_async(management,^{
        atomic_store(&self->video->stopDecode,YES);
        [self->video->condition lock];[self->video->condition broadcast];[self->video->condition unlock];
        StreamFeed*a=self->audio;
        if(a){atomic_store(&a->stop,YES);[a->condition lock];[a->condition broadcast];[a->condition unlock];}
        [self->video shutdownRender];
        if(self->feeds){
            // Closing the window is immediate. Keep resources owned until the
            // decoder workers actually return; never free a live context.
            dispatch_group_wait(self->feeds,DISPATCH_TIME_FOREVER);
        }
        [self->renderer flush];
        MediaSourceClose(self->video->source);self->video->source=NULL;
        if(a){MediaSourceClose(a->source);a->source=NULL;}
        atomic_store(&self->cleaned,YES);
    });
    return position;
}
-(void)afterStop:(dispatch_block_t)completion{
    dispatch_async(management,completion);
}
@end

// Historical direct-constructor ABI. It has no verified runtime-root input;
// leave the symbol available but reject creation rather than starting workers
// that cannot resolve their trusted runtime. Hosts use g0_host_coordinator_create.
void *g0_unified_create(void *view,const char*path,double absoluteStart,int audioTrack,const char*uid,
                        double audioOffset,double videoOffset,int mute,int requireHardware){
    return NULL;
}
int g0_unified_poll(void*p,double*sourceTime,uint64_t*presented,uint64_t*hardware,uint64_t*dropped){
    if(!p||!sourceTime||!presented||!hardware||!dropped)return -1;
    return [(__bridge NFPUnifiedSession*)p poll:sourceTime presented:presented hardware:hardware dropped:dropped];
}
double g0_unified_destroy(void*p){
    if(!p)return NAN;
    NFPUnifiedSession*s=CFBridgingRelease(p);return [s stop];
}

void g0_unified_limit(void *p,double sourceEnd){
    if(p&&isfinite(sourceEnd)){
        NFPUnifiedSession*s=(__bridge NFPUnifiedSession*)p;
        // CLI fixture starts at a confirmed zero format origin.
        atomic_store(&s->video->playbackLimit,sourceEnd);
    }
}
void g0_unified_stats(void*p){
    if(!p)return;
    NFPUnifiedSession*s=(__bridge NFPUnifiedSession*)p;UnifiedMetal*v=s->video;
    MediaSourceStats st;@synchronized(v){st=v->stats;}
    double now=hostSeconds(),position=CMTimeGetSeconds(s->sync.currentTime);
    printf("DYNAMIC_STATUS elapsed=%.6f pos=%.6f decoded=%llu hw=%llu sw=%llu submitted=%llu positive=%llu zero=%llu warmZero=%llu dropped=%llu late=%llu over5=%llu inflight=%llu qpeak=%llu phaseSamples=%llu warmTimed=%llu pipelineFrames=%d calibrationChanges=%llu clockFallback=%llu refreshMs=%.6f phaseMs=%.6f leadMs=%.3f maxReceiptMs=%.6f maxLateMs=%.6f lastPTS=%.6f audio=%llu aqueue=%llu astarve=%llu astatus=%ld\n",
      now-v->startHost,position,(unsigned long long)atomic_load(&v->decoded),(unsigned long long)st.hardwareFrames,(unsigned long long)st.softwareFrames,
      (unsigned long long)atomic_load(&v->submitted),(unsigned long long)atomic_load(&v->positive),(unsigned long long)atomic_load(&v->zeroActive),
      (unsigned long long)(atomic_load(&v->zeros)-atomic_load(&v->zeroActive)),(unsigned long long)atomic_load(&v->dropped),
      (unsigned long long)atomic_load(&v->late),(unsigned long long)atomic_load(&v->deadlineMiss),(unsigned long long)atomic_load(&v->inflight),
      (unsigned long long)atomic_load(&v->queuePeak),(unsigned long long)atomic_load(&v->phaseSamples),(unsigned long long)atomic_load(&v->timedWarmReceipts),atomic_load(&v->pipelineFrames),(unsigned long long)atomic_load(&v->calibrationChanges),(unsigned long long)atomic_load(&v->clockFallback),
      atomic_load(&v->refreshPeriod)*1000,atomic_load(&v->phaseAdjustment)*1000,atomic_load(&v->leadTime)*1000,
      atomic_load(&v->maxReceiptError),atomic_load(&v->maxScheduleLate),atomic_load(&v->lastSubmittedPTS),
      (unsigned long long)(s->audio?atomic_load(&s->audio->enqueued):0),(unsigned long long)(s->audio?atomic_load(&s->audio->peakQueued):0),
      (unsigned long long)(s->audio?atomic_load(&s->audio->queueStarvation):0),(long)s->renderer.status);fflush(stdout);
}
void g0_clock_stats(void*p){
    if(!p)return;
    NFPUnifiedSession*s=(__bridge NFPUnifiedSession*)p;
    printf("RATE_STATUS enabled=%d changes=%llu min=%.9f max=%.9f requested=%.9f actual=%.9f votes=%u phaseMs=%.6f\n",s->rateEnabled,(unsigned long long)s->rateChanges,s->minimumRate,s->maximumRate,s->requestedRate,s->sync.rate,atomic_load(&s->video->cadenceVotes),atomic_load(&s->video->phaseError)*1000);
    [s->clockMap printStats];
    StreamFeed*a=s->audio;if(a)printf("AUDIO_RECOVERY_STATUS gaps=%llu autoFlush=%llu recovered=%llu failed=%llu replayBuffers=%llu\n",(unsigned long long)atomic_load(&a->interruptions),(unsigned long long)atomic_load(&a->autoFlushes),(unsigned long long)atomic_load(&a->recoveries),(unsigned long long)atomic_load(&a->recoveryFailures),(unsigned long long)atomic_load(&a->replayBuffers));fflush(stdout);
}
double g0_unified_start_host(void*p){if(!p)return NAN;NFPUnifiedSession*s=(__bridge NFPUnifiedSession*)p;return s->video->startHost;}

// Stable G0 logical session with bounded, coordinated generation replacement.
@interface G0Coordinator:NSObject {
@public
    NSView *view;
    NSString *path,*uid,*runtimeRoot;
    NFPUnifiedSession *active,*retiring;
    dispatch_group_t pendingOperations;
    double nextStart,limit,audioOffset,videoOffset;
    int track,generation,retries;
    BOOL mute,hardware,recovering,failed,seekPending;
}
-(BOOL)openAt:(double)time;
-(void)replaceAt:(double)time recovery:(BOOL)recovery;
-(int)poll:(double*)time presented:(uint64_t*)presented hardware:(uint64_t*)decoded dropped:(uint64_t*)dropped;
@end
@implementation G0Coordinator
-(instancetype)init{
    if((self=[super init]))pendingOperations=dispatch_group_create();
    return self;
}
-(BOOL)openAt:(double)time{
    active=[NFPUnifiedSession new];
    active->sourceStart=time;active->path=path;active->runtimeRoot=runtimeRoot;active->track=track;active->preferHardware=hardware;active->audioOffset=audioOffset;active->videoOffset=videoOffset;
    if(![active configureView:view]){active=nil;return NO;}
    if(uid.length)active->renderer.audioOutputDeviceUniqueID=uid;
    active->renderer.muted=mute;
    if(isfinite(limit))atomic_store(&active->video->playbackLimit,limit);
    generation++;
    printf("GENERATION_OPEN %d %.9f\n",generation,time);fflush(stdout);
    [active prepare];return YES;
}
-(void)replaceAt:(double)time recovery:(BOOL)recovery{
    if(!active||retiring||!isfinite(time)){failed=YES;return;}
    nextStart=time;recovering=recovery;retiring=active;active=nil;
    [retiring stop];
    printf("GENERATION_RETIRE %d next=%.9f recovery=%d\n",generation,time,recovery);fflush(stdout);
}
-(int)poll:(double*)time presented:(uint64_t*)presented hardware:(uint64_t*)decoded dropped:(uint64_t*)dropped{
    if(failed)return -1;
    if(retiring){
        if(!atomic_load(&retiring->cleaned))return 1;
        retiring=nil;
        if(![self openAt:nextStart]){failed=YES;return -1;}
    }
    int status=[active poll:time presented:presented hardware:decoded dropped:dropped];
    if(status<0){
        // Recover at the last frame confirmed presented to the compositor.
        // lastSubmittedPTS is only a queued/scheduled position: after an audio
        // failure the render loop may have queued far ahead (or raced to EOF),
        // and rewinding to that point would skip real playback or terminate.
        // A generation that failed before its first active presentation (for
        // example during warm-up) has no lastPresentedSource; recover at its
        // own requested start instead.
        // lastPresentedSource is stored on the NORMALIZED session timeline
        // (f.pts = source ticks - origin), while replaceAt/MediaSourceOpenAtAbsolute
        // and sourceStart use ABSOLUTE source time. Convert once with this
        // generation's own origin before comparing or requesting; origin may
        // be negative, zero or positive and is never re-applied elsewhere.
        double tick=atomic_load(&active->video->lastPresentedSource);
        if(!isfinite(tick))tick=active->sourceStart;
        else tick=tick+active->origin;
        if(!isfinite(tick)){failed=YES;return -1;}
        if(tick<active->sourceStart)tick=active->sourceStart;
        if(++retries>2){failed=YES;return -1;}
        [self replaceAt:tick recovery:YES];
        return failed?-1:1;
    }
    // Retry budget bounds consecutive failed starts; once a recovered
    // generation has presented active frames it is no longer a failed start.
    if(retries>0&&status==2&&atomic_load(&active->video->positive)>=3)retries=0;
    return status;
}
@end
void *g0_coordinator_create(void *view,const char *path,double start,int track,const char *uid,int mute,int hardware,double limit,const char *runtimeRoot){
    if(!view||!path||!isfinite(start)||track<0||!runtimeRoot||runtimeRoot[0]!='/')return NULL;
    G0Coordinator*c=[G0Coordinator new];c->view=(__bridge NSView*)view;c->path=[NSString stringWithUTF8String:path];c->uid=uid?[NSString stringWithUTF8String:uid]:@"";c->runtimeRoot=[NSString stringWithUTF8String:runtimeRoot];c->track=track;c->mute=mute;c->hardware=hardware;c->limit=limit;
    if(![c openAt:start])return NULL;
    return (void*)CFBridgingRetain(c);
}
int g0_coordinator_poll(void*p,double*t,uint64_t*f,uint64_t*h,uint64_t*d){
    return p?[(__bridge G0Coordinator*)p poll:t presented:f hardware:h dropped:d]:-1;
}
int g0_coordinator_seek(void*p,double target){
    if(!p||!isfinite(target))return -1;
    G0Coordinator*c=(__bridge G0Coordinator*)p;
    if(!c->active||c->retiring||c->seekPending)return -1;
    if(!c->runtimeRoot.isAbsolutePath)return -1;
    NSString*worker=[c->runtimeRoot stringByAppendingPathComponent:@"runtime/bin/seek-worker"];
    NSString*library=[c->runtimeRoot stringByAppendingPathComponent:@"runtime/lib/libmpv.2.dylib"];
    c->seekPending=YES;
    dispatch_group_enter(c->pendingOperations);
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED,0),^{
        NSTask*task=[NSTask new];task.executableURL=[NSURL fileURLWithPath:worker];
        task.arguments=@[library,c->path,[NSString stringWithFormat:@"%.9f",target]];
        task.environment=@{@"PATH":@"/usr/bin:/bin",@"LANG":@"C"};
        NSPipe*out=[NSPipe pipe];task.standardOutput=out;task.standardError=NSFileHandle.fileHandleWithStandardError;
        NSError*error=nil;BOOL launched=[task launchAndReturnError:&error];
        if(launched)dispatch_after(dispatch_time(DISPATCH_TIME_NOW,10*NSEC_PER_SEC),dispatch_get_global_queue(QOS_CLASS_UTILITY,0),^{
            if(task.running)kill(task.processIdentifier,SIGKILL);
        });
        NSData*frame=launched?[out.fileHandleForReading readDataToEndOfFile]:nil;
        if(launched)[task waitUntilExit];
        BOOL valid=launched&&task.terminationStatus==0&&frame.length==320*180*4;
        dispatch_async(dispatch_get_main_queue(),^{
            c->seekPending=NO;
            if(!c->failed){
                if(!valid||!c->active||c->retiring){c->failed=YES;fprintf(stderr,"LIBMPV_SEEK_FAILURE\n");}
                else {
                    printf("LIBMPV_SEEK_CONFIRMED %.9f bytes=%lu\n",target,(unsigned long)frame.length);fflush(stdout);
                    [c replaceAt:target recovery:NO];
                }
            }
            dispatch_group_leave(c->pendingOperations);
        });
    });
    return 0;
}
int g0_coordinator_worker_pids(void*p,int*audioPid,int*videoPid){
    if(!p)return -1;G0Coordinator*c=(__bridge G0Coordinator*)p;
    if(!c->active)return -1;
    if(audioPid)*audioPid=c->active->audio&&c->active->audio->source?MediaSourceProcessID(c->active->audio->source):-1;
    if(videoPid)*videoPid=c->active->video&&c->active->video->source?MediaSourceProcessID(c->active->video->source):-1;
    return 0;
}
int g0_coordinator_generation(void*p){return p?((__bridge G0Coordinator*)p)->generation:0;}
double g0_coordinator_start(void*p){return p&&((__bridge G0Coordinator*)p)->active?((__bridge G0Coordinator*)p)->active->video->startHost:NAN;}
void g0_coordinator_destroy(void*p){
    if(!p)return;G0Coordinator*c=CFBridgingRelease(p);
    c->failed=YES;
    if(c->active)[c->active stop];
    if(c->retiring)[c->retiring stop];
}


void *g0_host_coordinator_create(void *view,const char *path,double start,int track,const char *uid,double audioOffset,double videoOffset,int mute,int hardware,const char *runtimeRoot){
    if(!view||!path||!isfinite(start)||track<0||!isfinite(audioOffset)||!isfinite(videoOffset)||fabs(audioOffset)>.2||fabs(videoOffset)>.2||!runtimeRoot||runtimeRoot[0]!='/')return NULL;
    G0Coordinator*c=[G0Coordinator new];c->view=(__bridge NSView*)view;c->path=[NSString stringWithUTF8String:path];c->uid=uid?[NSString stringWithUTF8String:uid]:@"";c->runtimeRoot=[NSString stringWithUTF8String:runtimeRoot];c->track=track;c->mute=mute;c->hardware=hardware;c->limit=INFINITY;c->audioOffset=audioOffset;c->videoOffset=videoOffset;
    if(![c openAt:start])return NULL;
    return (void*)CFBridgingRetain(c);
}
int g0_host_coordinator_worker_pids(void*p,int*audioPid,int*videoPid){return g0_coordinator_worker_pids(p,audioPid,videoPid);}
int g0_host_coordinator_diagnostics(void*p,char*out,size_t cap){
    if(!p||!out||!cap)return -1;
    G0Coordinator*c=(__bridge G0Coordinator*)p;out[0]=0;
    NFPUnifiedSession*a=c->active;
    int occlusionVisible=0,windowVisible=0,windowOnscreen=0;
    if(c->view.window){
        occlusionVisible=(c->view.window.occlusionState&NSWindowOcclusionStateVisible)?1:0;
        windowVisible=c->view.window.isVisible?1:0;
        windowOnscreen=c->view.window.screen!=nil?1:0;
    }
    if(!a){
        snprintf(out,cap,"generation=%d active=0 retiring=%d recovering=%d failed=%d seekPending=%d retries=%d windowVisible=%d occlusionVisible=%d windowOnscreen=%d",c->generation,c->retiring?1:0,c->recovering?1:0,c->failed?1:0,c->seekPending?1:0,c->retries,windowVisible,occlusionVisible,windowOnscreen);
        return 0;
    }
    UnifiedMetal*v=a->video;
    snprintf(out,cap,"generation=%d active=1 retiring=%d recovering=%d failed=%d seekPending=%d retries=%d windowVisible=%d occlusionVisible=%d windowOnscreen=%d prepared=%d started=%d openFailed=%d videoFailed=%d audioFailed=%d submitted=%llu positive=%llu zeroActive=%llu zeros=%llu timedWarmReceipts=%llu dropped=%llu decoded=%llu eof=%d lastVisible=%.6f phase=%.6f refreshMs=%.3f armed=%d inflight=%llu",
      c->generation,c->retiring?1:0,c->recovering?1:0,c->failed?1:0,c->seekPending?1:0,c->retries,windowVisible,occlusionVisible,windowOnscreen,
      (int)atomic_load(&a->prepared),(int)atomic_load(&a->started),(int)atomic_load(&a->openFailed),(int)atomic_load(&v->failed),
      (int)(a->audio?atomic_load(&a->audio->failed):0),
      (unsigned long long)atomic_load(&v->submitted),(unsigned long long)atomic_load(&v->positive),
      (unsigned long long)atomic_load(&v->zeroActive),(unsigned long long)atomic_load(&v->zeros),
      (unsigned long long)atomic_load(&v->timedWarmReceipts),(unsigned long long)atomic_load(&v->dropped),
      (unsigned long long)atomic_load(&v->decoded),(int)atomic_load(&v->eof),
      atomic_load(&v->lastVisible),atomic_load(&v->phase),atomic_load(&v->refreshPeriod)*1000.0,
      (int)atomic_load(&v->armed),(unsigned long long)atomic_load(&v->inflight));
    return 0;
}

double g0_host_coordinator_destroy_async(void*p,void(*completion)(void*),void*context){
    if(!p)return NAN;G0Coordinator*c=CFBridgingRelease(p);c->failed=YES;
    dispatch_group_t pending=c->pendingOperations;
    double position=c->nextStart;
    if(c->active){
        dispatch_group_enter(pending);
        position=[c->active stop];
        [c->active afterStop:^{dispatch_group_leave(pending);}];
    }
    if(c->retiring){
        dispatch_group_enter(pending);
        [c->retiring stop];
        [c->retiring afterStop:^{dispatch_group_leave(pending);}];
    }
    if(completion)dispatch_group_notify(pending,dispatch_get_global_queue(QOS_CLASS_UTILITY,0),^{completion(context);});
    return position;
}

double g0_host_coordinator_destroy(void*p){
    return g0_host_coordinator_destroy_async(p,NULL,NULL);
}
