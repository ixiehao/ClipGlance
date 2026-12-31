#import "MediaSource.h"
#include <libavformat/avformat.h>
#include <libavcodec/avcodec.h>
#include <libavutil/hwcontext.h>
#include <libavutil/channel_layout.h>
#include <libavutil/imgutils.h>
#include <libavutil/samplefmt.h>
#include <libswresample/swresample.h>
#include <libswscale/swscale.h>
#include <math.h>
#include <limits.h>

struct MediaSource {
    AVFormatContext *format;
    AVCodecContext *decoder;
    AVStream *stream;
    AVPacket *packet;
    AVFrame *frame;
    AVBufferRef *hwDevice;
    SwrContext *resampler;
    struct SwsContext *scaler;
    CVPixelBufferPoolRef softwarePool;
    CMAudioFormatDescriptionRef audioFormat;
    CMVideoFormatDescriptionRef cachedVideoFormat;
    BOOL video,requireHardware,eof,flushed,packetPending,exactStart;
    int audioRate;
    enum AVSampleFormat audioInputFormat;
    AVChannelLayout audioInputLayout;
    CMTime start,origin,lastPTS,lastAudioEnd;
    MediaSourceStats stats;
    char error[256];
};

static void fail(MediaSource *s,const char *message,int code){
    char detail[128]="";
    if(code<0)av_strerror(code,detail,sizeof(detail));
    snprintf(s->error,sizeof(s->error),"%s%s%s (%d)",message,detail[0]?": ":"",detail,code);
}
static CMTime ticks(int64_t value,AVRational base){
    if(value==AV_NOPTS_VALUE||base.num<=0||base.den<=0)return kCMTimeInvalid;
    __int128 n=(__int128)value*base.num;
    if(n>INT64_MAX||n<INT64_MIN)return kCMTimeInvalid;
    return CMTimeMake((int64_t)n,base.den);
}
static enum AVPixelFormat chooseFormat(AVCodecContext *ctx,const enum AVPixelFormat *formats){
    MediaSource *s=ctx->opaque;
    for(const enum AVPixelFormat *p=formats;*p!=AV_PIX_FMT_NONE;p++)if(*p==AV_PIX_FMT_VIDEOTOOLBOX)return *p;
    if(s->requireHardware){fail(s,"hardware pixel format unavailable",-1);return AV_PIX_FMT_NONE;}
    for(const enum AVPixelFormat *p=formats;*p!=AV_PIX_FMT_NONE;p++){
        const AVPixFmtDescriptor *desc=av_pix_fmt_desc_get(*p);
        if(desc&&!(desc->flags&AV_PIX_FMT_FLAG_HWACCEL))return *p;
    }
    return AV_PIX_FMT_NONE;
}
void MediaSourceClose(MediaSource *s){
    if(!s)return;
    if(s->softwarePool)CVPixelBufferPoolRelease(s->softwarePool);
    if(s->audioFormat)CFRelease(s->audioFormat);
    if(s->cachedVideoFormat)CFRelease(s->cachedVideoFormat);
    sws_freeContext(s->scaler);swr_free(&s->resampler);av_channel_layout_uninit(&s->audioInputLayout);
    av_packet_free(&s->packet);av_frame_free(&s->frame);avcodec_free_context(&s->decoder);
    av_buffer_unref(&s->hwDevice);avformat_close_input(&s->format);free(s);
}
static MediaSource *openSource(const char *path,BOOL video,int track,BOOL requireHardware,double startSeconds,BOOL absolute,int (*interrupt)(void *),void *opaque){
    if(!path||path[0]!='/'||!isfinite(startSeconds)||(!absolute&&startSeconds<0)||track<0)return NULL;
    MediaSource *s=calloc(1,sizeof(*s));if(!s)return NULL;
    s->video=video;s->requireHardware=requireHardware;s->lastPTS=kCMTimeInvalid;s->lastAudioEnd=kCMTimeInvalid;
    s->format=avformat_alloc_context();if(!s->format)goto error;
    s->format->interrupt_callback=(AVIOInterruptCB){interrupt,opaque};
    AVDictionary *options=NULL;av_dict_set(&options,"protocol_whitelist","file,pipe",0);
    int rc=avformat_open_input(&s->format,path,NULL,&options);av_dict_free(&options);
    if(rc<0){fail(s,"open local media",rc);goto error;}
    if((rc=avformat_find_stream_info(s->format,NULL))<0){fail(s,"stream information",rc);goto error;}
    int index=-1;
    if(video)index=av_find_best_stream(s->format,AVMEDIA_TYPE_VIDEO,-1,-1,NULL,0);
    else{
        for(unsigned i=0;i<s->format->nb_streams;i++)if(s->format->streams[i]->codecpar->codec_type==AVMEDIA_TYPE_AUDIO){
            if(track--==0){index=(int)i;break;}
        }
    }
    if(index<0){fail(s,"requested stream absent",index);goto error;}
    s->stream=s->format->streams[index];s->stats.streamIndex=index;
    const AVCodec *codec=avcodec_find_decoder(s->stream->codecpar->codec_id);
    if(!codec){fail(s,"decoder unavailable",-1);goto error;}
    snprintf(s->stats.codec,sizeof(s->stats.codec),"%s",codec->name);
    s->decoder=avcodec_alloc_context3(codec);if(!s->decoder)goto error;
    if((rc=avcodec_parameters_to_context(s->decoder,s->stream->codecpar))<0){fail(s,"decoder parameters",rc);goto error;}
    s->decoder->pkt_timebase=s->stream->time_base;
    // A fixed, conservative count avoids competing with the hardware decoder
    // or allocating unbounded software decoder workers under system load.
    s->decoder->thread_count=2;
    if(video){
        BOOL supports=NO;
        for(int i=0;;i++){
            const AVCodecHWConfig *cfg=avcodec_get_hw_config(codec,i);if(!cfg)break;
            if(cfg->device_type==AV_HWDEVICE_TYPE_VIDEOTOOLBOX && (cfg->methods&AV_CODEC_HW_CONFIG_METHOD_HW_DEVICE_CTX)){supports=YES;break;}
        }
        if(supports&&av_hwdevice_ctx_create(&s->hwDevice,AV_HWDEVICE_TYPE_VIDEOTOOLBOX,NULL,NULL,0)>=0){
            s->decoder->hw_device_ctx=av_buffer_ref(s->hwDevice);
            s->decoder->get_format=chooseFormat;s->decoder->opaque=s;
            s->decoder->extra_hw_frames=16;
        }else if(requireHardware){fail(s,"VideoToolbox unavailable",-1);goto error;}
        s->stats.width=s->decoder->width;s->stats.height=s->decoder->height;
    }
    if((rc=avcodec_open2(s->decoder,codec,NULL))<0){fail(s,"decoder open",rc);goto error;}
    s->packet=av_packet_alloc();s->frame=av_frame_alloc();if(!s->packet||!s->frame)goto error;
    // A shared format origin is computed identically in both independent
    // demux contexts, retaining the stream-relative audio/video offset.
    if(s->format->start_time!=AV_NOPTS_VALUE)s->origin=CMTimeMake(s->format->start_time,AV_TIME_BASE);
    else{
        s->origin=kCMTimeInvalid;
        for(unsigned i=0;i<s->format->nb_streams;i++){
            AVStream *stream=s->format->streams[i];if(stream->codecpar->codec_type!=AVMEDIA_TYPE_AUDIO&&stream->codecpar->codec_type!=AVMEDIA_TYPE_VIDEO)continue;
            CMTime t=ticks(stream->start_time,stream->time_base);
            if(CMTIME_IS_NUMERIC(t)&&(!CMTIME_IS_NUMERIC(s->origin)||CMTimeCompare(t,s->origin)<0))s->origin=t;
        }
        if(!CMTIME_IS_NUMERIC(s->origin)){fail(s,"unknown source timeline origin",-1);goto error;}
    }
    s->start=CMTimeMakeWithSeconds(startSeconds,1000000000);s->stats.origin=CMTimeGetSeconds(s->origin);
    if(absolute){
        if(video){
            double tickValue=startSeconds/av_q2d(s->stream->time_base);
            if(!isfinite(tickValue)||tickValue<=-0x1p63||tickValue>=0x1p63){fail(s,"source tick outside range",-1);goto error;}
            int64_t integerTick=llround(tickValue);
            CMTime exact=ticks(integerTick,s->stream->time_base);
            if(!CMTIME_IS_NUMERIC(exact)||fabs(CMTimeGetSeconds(exact)-startSeconds)>0.000000001){
                fail(s,"input is not a confirmed source tick",-1);goto error;
            }
            s->start=exact;s->exactStart=YES;
        }
        s->start=CMTimeSubtract(s->start,s->origin);
    }
    if(CMTimeCompare(s->start,kCMTimeZero)<0){fail(s,"requested source time before shared origin",-1);goto error;}
    // Non-indexed packet streams may seek to a non-IDR or EOF. Near their
    // beginning, decode sequentially from the demuxer's initial packet; for
    // longer offsets use normal seek and require the exact requested frame.
    const char*demux=s->format->iformat->name;
    BOOL nearUnindexed=(strstr(demux,"mpegts")!=NULL||!strcmp(demux,"mpeg")||!strcmp(demux,"flv"))&&CMTimeGetSeconds(s->start)<=10;
    if(CMTimeCompare(s->start,kCMTimeZero)>0&&!nearUnindexed){
        CMTime absolute=CMTimeAdd(s->start,s->origin);
        int64_t target=av_rescale_q(absolute.value,(AVRational){1,absolute.timescale},s->stream->time_base);
        if((rc=av_seek_frame(s->format,index,target,AVSEEK_FLAG_BACKWARD))<0){fail(s,"source seek",rc);goto error;}
        avcodec_flush_buffers(s->decoder);
    }
    return s;
error:
    fprintf(stderr,"MEDIA_OPEN_ERROR %s\n",s->error[0]?s->error:"allocation failure");
    MediaSourceClose(s);return NULL;
}
MediaSource *MediaSourceOpen(const char *path,BOOL video,int track,BOOL requireHardware,double startSeconds){
    return openSource(path,video,track,requireHardware,startSeconds,NO,NULL,NULL);
}
MediaSource *MediaSourceOpenAtAbsolute(const char *path,BOOL video,int track,BOOL requireHardware,double sourceSeconds){
    return openSource(path,video,track,requireHardware,sourceSeconds,YES,NULL,NULL);
}
MediaSource *MediaSourceOpenAtAbsoluteCancelable(const char *path,BOOL video,int track,BOOL requireHardware,double sourceSeconds,int(*interrupt)(void*),void*opaque){
    return openSource(path,video,track,requireHardware,sourceSeconds,YES,interrupt,opaque);
}
// Returns a decoded presentation-ordered AVFrame; retains unsent packets
// through EAGAIN and drains delayed B-frames at EOF.
static int decode(MediaSource *s){
    av_frame_unref(s->frame);
    for(;;){
        int rc=avcodec_receive_frame(s->decoder,s->frame);
        if(rc==0)return 1;
        if(rc==AVERROR_EOF)return 0;
        if(rc!=AVERROR(EAGAIN)){fail(s,"receive frame",rc);return -1;}
        if(s->packetPending){
            rc=avcodec_send_packet(s->decoder,s->packet);
            if(rc==AVERROR(EAGAIN))continue;
            av_packet_unref(s->packet);s->packetPending=NO;
            if(rc<0){fail(s,"send packet",rc);return -1;}
            continue;
        }
        if(s->eof){
            if(s->flushed){fail(s,"decoder did not finish draining",AVERROR(EAGAIN));return -1;}
            rc=avcodec_send_packet(s->decoder,NULL);
            if(rc==AVERROR(EAGAIN))continue;
            if(rc<0&&rc!=AVERROR_EOF){fail(s,"decoder flush",rc);return -1;}
            s->flushed=YES;continue;
        }
        rc=av_read_frame(s->format,s->packet);
        if(rc==AVERROR_EOF){s->eof=YES;continue;}
        if(rc<0){fail(s,"read packet",rc);return -1;}
        if(s->packet->stream_index!=s->stats.streamIndex){av_packet_unref(s->packet);continue;}
        s->packetPending=YES;
    }
}
static CVPixelBufferRef videoPixelBuffer(MediaSource *s){
    AVFrame *f=s->frame;
    if(f->format==AV_PIX_FMT_VIDEOTOOLBOX&&f->data[3]){
        CVPixelBufferRef image=(CVPixelBufferRef)f->data[3];
        s->stats.hardwareFrames++;
        return CVPixelBufferRetain(image);
    }
    if(s->requireHardware){fail(s,"unexpected software video frame",-1);return NULL;}
    const AVPixFmtDescriptor *descriptor=av_pix_fmt_desc_get(f->format);
    if(!descriptor||descriptor->comp[0].depth>8){fail(s,"software format unsupported for SDR path",-1);return NULL;}
    if(!s->softwarePool){
        NSDictionary *attrs=@{(id)kCVPixelBufferWidthKey:@(f->width),(id)kCVPixelBufferHeightKey:@(f->height),
            (id)kCVPixelBufferPixelFormatTypeKey:@(kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange),
            (id)kCVPixelBufferIOSurfacePropertiesKey:@{},(id)kCVPixelBufferMetalCompatibilityKey:@YES};
        if(CVPixelBufferPoolCreate(kCFAllocatorDefault,NULL,(__bridge CFDictionaryRef)attrs,&s->softwarePool)!=kCVReturnSuccess){fail(s,"software pixel pool",-1);return NULL;}
    }
    CVPixelBufferRef image=NULL;
    if(CVPixelBufferPoolCreatePixelBuffer(kCFAllocatorDefault,s->softwarePool,&image)!=kCVReturnSuccess)return NULL;
    if(CVPixelBufferGetWidth(image)!=f->width||CVPixelBufferGetHeight(image)!=f->height){CVPixelBufferRelease(image);fail(s,"stream dimensions changed",-1);return NULL;}
    s->scaler=sws_getCachedContext(s->scaler,f->width,f->height,f->format,f->width,f->height,AV_PIX_FMT_NV12,SWS_BILINEAR,NULL,NULL,NULL);
    if(!s->scaler){CVPixelBufferRelease(image);return NULL;}
    CVPixelBufferLockBaseAddress(image,0);uint8_t *data[4]={CVPixelBufferGetBaseAddressOfPlane(image,0),CVPixelBufferGetBaseAddressOfPlane(image,1)};
    int strides[4]={(int)CVPixelBufferGetBytesPerRowOfPlane(image,0),(int)CVPixelBufferGetBytesPerRowOfPlane(image,1)};
    int rc=sws_scale(s->scaler,(const uint8_t *const*)f->data,f->linesize,0,f->height,data,strides);
    CVPixelBufferUnlockBaseAddress(image,0);
    if(rc!=f->height){CVPixelBufferRelease(image);fail(s,"software pixel conversion",rc);return NULL;}
    s->stats.softwareFrames++;return image;
}
static int makeVideo(MediaSource *s,CMTime pts,CMSampleBufferRef *output){
    CVPixelBufferRef image=videoPixelBuffer(s);if(!image)return -1;
    if(s->cachedVideoFormat&&!CMVideoFormatDescriptionMatchesImageBuffer(s->cachedVideoFormat,image)){CFRelease(s->cachedVideoFormat);s->cachedVideoFormat=NULL;}
    OSStatus rc=noErr;
    if(!s->cachedVideoFormat)rc=CMVideoFormatDescriptionCreateForImageBuffer(kCFAllocatorDefault,image,&s->cachedVideoFormat);
    if(rc==noErr){
        CMTime duration=ticks(s->frame->duration,s->stream->time_base);if(!CMTIME_IS_NUMERIC(duration)||CMTimeCompare(duration,kCMTimeZero)<=0)duration=kCMTimeInvalid;
        CMSampleTimingInfo timing={duration,pts,kCMTimeInvalid};
        rc=CMSampleBufferCreateReadyWithImageBuffer(kCFAllocatorDefault,image,s->cachedVideoFormat,&timing,output);
    }
    CVPixelBufferRelease(image);
    if(rc||!*output){fail(s,"video sample buffer",(int)rc);return -1;}
    return 1;
}
static int makeAudio(MediaSource *s,CMTime pts,CMSampleBufferRef *output){
    AVFrame *f=s->frame;int rate=f->sample_rate;
    if(rate<=0||f->nb_samples<=0||f->ch_layout.nb_channels<=0){fail(s,"audio format invalid",-1);return -1;}
    if(!s->resampler){
        AVChannelLayout stereo=AV_CHANNEL_LAYOUT_STEREO;
        if(swr_alloc_set_opts2(&s->resampler,&stereo,AV_SAMPLE_FMT_FLT,rate,&f->ch_layout,f->format,rate,0,NULL)<0||swr_init(s->resampler)<0){fail(s,"audio layout converter",-1);return -1;}
        s->audioRate=rate;s->audioInputFormat=f->format;av_channel_layout_copy(&s->audioInputLayout,&f->ch_layout);
        AudioStreamBasicDescription asbd={0};asbd.mSampleRate=rate;asbd.mFormatID=kAudioFormatLinearPCM;asbd.mFormatFlags=kLinearPCMFormatFlagIsFloat|kAudioFormatFlagIsPacked;
        asbd.mBytesPerPacket=8;asbd.mFramesPerPacket=1;asbd.mBytesPerFrame=8;asbd.mChannelsPerFrame=2;asbd.mBitsPerChannel=32;
        if(CMAudioFormatDescriptionCreate(kCFAllocatorDefault,&asbd,0,NULL,0,NULL,NULL,&s->audioFormat)!=noErr){fail(s,"PCM format description",-1);return -1;}
        s->stats.audioRate=rate;s->stats.channels=2;
    }
    if(rate!=s->audioRate||s->audioInputFormat!=f->format||av_channel_layout_compare(&s->audioInputLayout,&f->ch_layout)){fail(s,"audio format changed",-1);return -1;}
    int capacity=swr_get_out_samples(s->resampler,f->nb_samples);
    if(capacity<=0||capacity>1000000){fail(s,"audio sample capacity",-1);return -1;}
    float *pcm=av_malloc_array((size_t)capacity*2,sizeof(float));if(!pcm)return -1;
    uint8_t *out[]={(uint8_t*)pcm};
    int count=swr_convert(s->resampler,out,capacity,(const uint8_t**)f->extended_data,f->nb_samples);
    if(count!=f->nb_samples){av_free(pcm);fail(s,"unexpected resampling delay",count);return -1;}
    int skip=0;
    if(CMTimeCompare(pts,s->start)<0){
        CMTime delta=CMTimeSubtract(s->start,pts);
        skip=(int)MIN(count,CMTimeConvertScale(delta,rate,kCMTimeRoundingMethod_RoundAwayFromZero).value);
        pts=CMTimeAdd(pts,CMTimeMake(skip,rate));count-=skip;
    }
    if(count<=0){av_free(pcm);return 0;}
    if(CMTIME_IS_NUMERIC(s->lastAudioEnd)){
        double gap=CMTimeGetSeconds(CMTimeSubtract(pts,s->lastAudioEnd));
        // Packet time bases such as MKV milliseconds round PCM boundaries.
        // Snap only differences within one source time-base tick, never a
        // true offset or a gap exceeding this explicit quantization bound.
        double tolerance=av_q2d(s->stream->time_base)+1.0/rate;
        if(fabs(gap)<=tolerance)pts=s->lastAudioEnd;
        else{s->stats.discontinuities++;if(gap<0){av_free(pcm);fail(s,"overlapping audio samples",-1);return -1;}}
    }
    CMBlockBufferRef bytes=NULL;
    size_t length=(size_t)count*8;
    OSStatus rc=CMBlockBufferCreateWithMemoryBlock(kCFAllocatorDefault,NULL,length,kCFAllocatorDefault,NULL,0,length,0,&bytes);
    if(!rc)rc=CMBlockBufferReplaceDataBytes(pcm+skip*2,bytes,0,length);av_free(pcm);
    if(!rc){
        CMSampleTimingInfo timing={CMTimeMake(1,rate),pts,kCMTimeInvalid};size_t sampleSize=8;
        rc=CMSampleBufferCreateReady(kCFAllocatorDefault,bytes,s->audioFormat,count,1,&timing,1,&sampleSize,output);
    }
    if(bytes)CFRelease(bytes);
    if(rc||!*output){fail(s,"audio sample buffer",(int)rc);return -1;}
    s->lastAudioEnd=CMTimeAdd(pts,CMTimeMake(count,rate));s->stats.audioSamples+=count;return 1;
}
int MediaSourceNext(MediaSource*s,CMSampleBufferRef*output){
    if(!s||!output)return -1;*output=NULL;
    for(;;){
        int rc=decode(s);
        if(rc==0&&s->exactStart&&s->stats.frames==0){s->stats.rejectedPTS++;fail(s,"EOF before exact requested source frame",AVERROR_INVALIDDATA);return -1;}
        if(rc<=0)return rc;
        int64_t ts=s->frame->best_effort_timestamp;
        CMTime pts=CMTimeSubtract(ticks(ts,s->stream->time_base),s->origin);
        if(!CMTIME_IS_NUMERIC(pts)){s->stats.rejectedPTS++;fail(s,"missing frame timestamp",-1);return -1;}
        if(s->video&&CMTimeCompare(pts,s->start)<0)continue;
        if(s->video&&s->exactStart&&s->stats.frames==0&&CMTimeCompare(pts,s->start)!=0){
            s->stats.rejectedPTS++;fail(s,"decoder did not return requested first source frame",-1);return -1;
        }
        if(s->video&&CMTIME_IS_NUMERIC(s->lastPTS)&&CMTimeCompare(pts,s->lastPTS)<=0){s->stats.rejectedPTS++;fail(s,"nonmonotonic video timestamp",-1);return -1;}
        rc=s->video?makeVideo(s,pts,output):makeAudio(s,pts,output);
        if(rc<0)return -1;
        if(rc==0)continue;
        s->lastPTS=pts;s->stats.frames++;return 1;
    }
}
MediaSourceStats MediaSourceGetStats(MediaSource*s){return s?s->stats:(MediaSourceStats){0};}
const char *MediaSourceError(MediaSource*s){return s?s->error:"source unavailable";}
