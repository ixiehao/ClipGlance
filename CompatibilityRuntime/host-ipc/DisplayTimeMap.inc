// Piecewise affine source -> renderer time. Rates change only when the
// audio feeder reaches the first not-yet-queued source packet.
typedef struct { double source,output,speed; } G0TimeSegment;
@interface G0TimeMap:NSObject{
    NSLock *lock;
    NSMutableData *segments;
    _Atomic double nextSpeed,lastSource,minSpeed,maxSpeed;
    _Atomic uint64_t changes,resampledPackets;
}
-(double)outputForSource:(double)source;
-(double)sourceForOutput:(double)output;
-(void)requestSpeed:(double)speed;
-(void)applyAtSource:(double)source;
-(double)requestedSpeed;
-(double)lastAnchor;
-(void)printStats;
-(CMSampleBufferRef)copyMappedAudio:(CMSampleBufferRef)sample;
@end
@implementation G0TimeMap
-(instancetype)init{
    if((self=[super init])){
        lock=[NSLock new];segments=[NSMutableData data];
        G0TimeSegment base={0,0,1};[segments appendBytes:&base length:sizeof(base)];
        atomic_store(&nextSpeed,1);atomic_store(&minSpeed,1);atomic_store(&maxSpeed,1);
    }
    return self;
}
-(G0TimeSegment)segmentFor:(double)value output:(BOOL)output{
    // lock is held by caller.
    const G0TimeSegment *a=segments.bytes;
    NSUInteger lo=0,hi=segments.length/sizeof(*a);
    while(lo+1<hi){NSUInteger m=lo+(hi-lo)/2;if((output?a[m].output:a[m].source)<=value)lo=m;else hi=m;}
    return a[lo];
}
-(double)outputForSource:(double)source{
    [lock lock];G0TimeSegment s=[self segmentFor:source output:NO];
    double out=s.output+(source-s.source)/s.speed;[lock unlock];return out;
}
-(double)sourceForOutput:(double)output{
    [lock lock];G0TimeSegment s=[self segmentFor:output output:YES];
    double source=s.source+(output-s.output)*s.speed;[lock unlock];return source;
}
-(void)requestSpeed:(double)speed{if(isfinite(speed)&&speed>=.997&&speed<=1.003)atomic_store(&nextSpeed,speed);}
-(double)requestedSpeed{return atomic_load(&nextSpeed);}
-(double)lastAnchor{return atomic_load(&lastSource);}
-(void)applyAtSource:(double)source{
    if(!isfinite(source)||source<0)return;
    double speed=atomic_load(&nextSpeed);
    [lock lock];
    G0TimeSegment last;[segments getBytes:&last range:NSMakeRange(segments.length-sizeof(last),sizeof(last))];
    if(source>last.source&&fabs(speed-last.speed)>.000075){
        G0TimeSegment next={source,last.output+(source-last.source)/last.speed,speed};
        [segments appendBytes:&next length:sizeof(next)];
        atomic_store(&lastSource,source);atomic_store(&minSpeed,fmin(atomic_load(&minSpeed),speed));atomic_store(&maxSpeed,fmax(atomic_load(&maxSpeed),speed));
        atomic_fetch_add(&changes,1);
        printf("RATE_SEGMENT source=%.9f output=%.9f speed=%.9f\n",next.source,next.output,next.speed);fflush(stdout);
    }
    [lock unlock];
}
static float g0ResampleValue(const float*pcm,int count,double pos,int channel){
    // Windowed sinc interpolation, eight taps, bounded at packet edges.
    // Rates are within 0.3%; no downsampling beyond that bounded range.
    static float taps[1024][8];static dispatch_once_t once;
    dispatch_once(&once,^{
        for(int i=0;i<1024;i++){
            double f=(double)i/1024,weight=0;
            for(int k=0;k<8;k++){
                double x=f-(k-3);
                double a=fabs(x)<1e-12?1:sin(M_PI*x)/(M_PI*x);
                double b=fabs(x)<1e-12?1:sin(M_PI*x/4)/(M_PI*x/4);
                double v=fabs(x)<4?a*b:0;taps[i][k]=(float)v;weight+=v;
            }
            for(int k=0;k<8;k++)taps[i][k]/=(float)weight;
        }
    });
    int base=(int)floor(pos);
    int phase=(int)floor((pos-base)*1024);phase=MAX(0,MIN(1023,phase));
    float value=0;
    for(int k=0;k<8;k++){
        int i=MAX(0,MIN(count-1,base+k-3));
        value+=pcm[2*i+channel]*taps[phase][k];
    }
    return value;
}
-(CMSampleBufferRef)copyMappedAudio:(CMSampleBufferRef)sample{
    CMFormatDescriptionRef format=CMSampleBufferGetFormatDescription(sample);
    const AudioStreamBasicDescription*fmt=CMAudioFormatDescriptionGetStreamBasicDescription(format);
    CMItemCount n=CMSampleBufferGetNumSamples(sample);
    if(!fmt||fmt->mFormatID!=kAudioFormatLinearPCM||fmt->mChannelsPerFrame!=2||fmt->mBytesPerFrame!=8||
       !(fmt->mFormatFlags&kAudioFormatFlagIsFloat)||n<=0||n>1000000||fmt->mSampleRate<=0||fmt->mSampleRate>192000)return NULL;
    int rate=(int)llround(fmt->mSampleRate);
    double source=CMTimeGetSeconds(CMSampleBufferGetPresentationTimeStamp(sample));
    if(!isfinite(source)||source<0)return NULL;
    [self applyAtSource:source];
    double mapped=[self outputForSource:source],end=[self outputForSource:source+(double)n/rate];
    if(!isfinite(mapped)||!isfinite(end)||mapped<0||end<=mapped)return NULL;
    int64_t beginTick=llround(mapped*rate),endTick=llround(end*rate);
    int64_t count=endTick-beginTick;
    if(count<=0||count>1000100||llabs(count-n)>n*.004+2)return NULL;
    CMSampleBufferRef out=NULL;
    CMSampleTimingInfo timing={CMTimeMake(1,rate),CMTimeMake(beginTick,rate),kCMTimeInvalid};
    if(count==n){
        // Reuse PCM at nominal packet length; gain changes remain continuous.
        if(CMSampleBufferCreateCopyWithNewTiming(kCFAllocatorDefault,sample,1,&timing,&out)!=noErr)return NULL;
        return out;
    }
    float *input=malloc((size_t)n*8),*output=malloc((size_t)count*8);
    if(!input||!output){free(input);free(output);return NULL;}
    CMBlockBufferRef bytes=CMSampleBufferGetDataBuffer(sample);
    if(!bytes||CMBlockBufferCopyDataBytes(bytes,0,(size_t)n*8,input)!=noErr){free(input);free(output);return NULL;}
    for(int64_t i=0;i<count;i++){
        double pos=(((double)(beginTick+i)/rate-mapped)/(end-mapped))*n;
        output[2*i]=g0ResampleValue(input,(int)n,pos,0);
        output[2*i+1]=g0ResampleValue(input,(int)n,pos,1);
    }
    CMBlockBufferRef data=NULL;
    OSStatus status=CMBlockBufferCreateWithMemoryBlock(kCFAllocatorDefault,NULL,(size_t)count*8,kCFAllocatorDefault,NULL,0,(size_t)count*8,0,&data);
    if(!status)status=CMBlockBufferReplaceDataBytes(output,data,0,(size_t)count*8);
    free(input);free(output);
    if(!status){size_t size=8;status=CMSampleBufferCreateReady(kCFAllocatorDefault,data,format,count,1,&timing,1,&size,&out);}
    if(data)CFRelease(data);
    if(status){if(out)CFRelease(out);return NULL;}
    atomic_fetch_add(&resampledPackets,1);return out;
}
-(void)printStats{
    [lock lock];G0TimeSegment last;[segments getBytes:&last range:NSMakeRange(segments.length-sizeof(last),sizeof(last))];[lock unlock];
    printf("MAP_STATUS changes=%llu resampledPackets=%llu min=%.9f max=%.9f lastSource=%.9f lastOutput=%.9f speed=%.9f requested=%.9f\n",(unsigned long long)atomic_load(&changes),(unsigned long long)atomic_load(&resampledPackets),atomic_load(&minSpeed),atomic_load(&maxSpeed),last.source,last.output,last.speed,atomic_load(&nextSpeed));fflush(stdout);
}
@end
