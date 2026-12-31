#import "MediaIPC.h"
#include <spawn.h>
#include <sys/wait.h>
#include <signal.h>
#include <fcntl.h>
#include <sys/mman.h>
#include <math.h>
#include <stdlib.h>
#include <limits.h>
struct MediaSource {
    pid_t child;int request,response;BOOL video;unsigned char *shared;
    MediaSourceStats stats;char error[256];int(*interrupt)(void*);void*opaque;
};
void MediaSourceClose(MediaSource*s){
    if(!s)return;
    if(s->request>=0)close(s->request);
    if(s->response>=0)close(s->response);
    if(s->shared&&s->shared!=MAP_FAILED)munmap(s->shared,IPC_LIMIT);
    if(s->child>0){
        int status=0;pid_t waited=0;
        for(int i=0;i<20;i++){waited=waitpid(s->child,&status,WNOHANG);if(waited!=0)break;usleep(10000);}
        if(waited==0){kill(s->child,SIGKILL);while(waitpid(s->child,&status,0)<0&&errno==EINTR){}}
    }
    free(s);
}
static int readPacket(MediaSource*s,IPCPacket*h){
    if(ipcRead(s->response,h,sizeof *h,s->interrupt,s->opaque)||h->magic!=IPC_MAGIC||h->bytes>IPC_LIMIT){
        snprintf(s->error,sizeof s->error,"IPC interrupted, truncated or invalid header");return -1;
    }
    s->stats=h->stats;memcpy(s->error,h->error,sizeof s->error);s->error[sizeof s->error-1]=0;return 0;
}
MediaSource *MediaSourceOpenAtAbsoluteCancelableRuntime(const char *runtimeRoot,const char *path,BOOL video,int track,BOOL hw,double sec,int(*interrupt)(void*),void*opaque){
    char workerBuffer[PATH_MAX];
    if(!runtimeRoot||runtimeRoot[0]!='/'||strlen(runtimeRoot)>PATH_MAX-64||!path||!isfinite(sec))return NULL;
    snprintf(workerBuffer,sizeof workerBuffer,"%s/runtime/bin/media-worker",runtimeRoot);
    const char *worker=workerBuffer;
    MediaSource*s=calloc(1,sizeof *s);if(!s)return NULL;s->request=s->response=-1;
    int req[2]={-1,-1},res[2]={-1,-1};
    char name[]="/private/tmp/nfp-shared-XXXXXX";int fd=mkstemp(name);
    if(fd<0)goto fail;
    unlink(name);fcntl(fd,F_SETFD,FD_CLOEXEC);
    if(ftruncate(fd,IPC_LIMIT))goto fail;
    s->shared=mmap(NULL,IPC_LIMIT,PROT_READ|PROT_WRITE,MAP_SHARED,fd,0);
    if(s->shared==MAP_FAILED)goto fail;
    if(pipe(req)||pipe(res))goto fail;
    for(int i=0;i<2;i++){fcntl(req[i],F_SETFD,FD_CLOEXEC);fcntl(res[i],F_SETFD,FD_CLOEXEC);}
    fcntl(req[1],F_SETNOSIGPIPE,1);
    posix_spawn_file_actions_t a;posix_spawn_file_actions_init(&a);
    int sharedTarget=200;
    while(sharedTarget==fd||sharedTarget==req[0]||sharedTarget==req[1]||sharedTarget==res[0]||sharedTarget==res[1])sharedTarget++;
    posix_spawn_file_actions_adddup2(&a,fd,sharedTarget);posix_spawn_file_actions_adddup2(&a,req[0],STDIN_FILENO);posix_spawn_file_actions_adddup2(&a,res[1],STDOUT_FILENO);
    for(int i=0;i<2;i++){posix_spawn_file_actions_addclose(&a,req[i]);posix_spawn_file_actions_addclose(&a,res[i]);}
    char t[24],start[64];snprintf(t,sizeof t,"%d",track);snprintf(start,sizeof start,"%.17g",sec);
    char *args[]={(char*)worker,(char*)path,video?"1":"0",t,hw?"1":"0",start,NULL};
    char fdEnv[32];snprintf(fdEnv,sizeof fdEnv,"NFP_SHARED_FD=%d",sharedTarget);
    char *env[]={"PATH=/usr/bin:/bin","LANG=C",fdEnv,NULL};
    int rc=posix_spawn(&s->child,worker,&a,NULL,args,env);posix_spawn_file_actions_destroy(&a);
    if(rc){s->child=0;goto fail;}
    close(fd);fd=-1;
    close(req[0]);req[0]=-1;close(res[1]);res[1]=-1;
    s->request=req[1];req[1]=-1;s->response=res[0];res[0]=-1;
    s->video=video;s->interrupt=interrupt;s->opaque=opaque;
    IPCPacket h;
    if(readPacket(s,&h)||h.kind!=0||h.result!=1)goto fail;
    fprintf(stderr,"IPC_OPEN pid=%d track=%s source=%.9f origin=%.9f\n",s->child,video?"video":"audio",sec,s->stats.origin);
    return s;
fail:
    if(fd>=0)close(fd);
    for(int i=0;i<2;i++){if(req[i]>=0)close(req[i]);if(res[i]>=0)close(res[i]);}
    MediaSourceClose(s);return NULL;
}
MediaSource *MediaSourceOpenAtAbsoluteCancelable(const char *path,BOOL video,int track,BOOL hw,double sec,int(*interrupt)(void*),void*opaque){
    (void)path;(void)video;(void)track;(void)hw;(void)sec;(void)interrupt;(void)opaque;
    /* Retired: the host bridge must pass a verified runtime root explicitly. */
    return NULL;
}
MediaSource *MediaSourceOpenAtAbsolute(const char*p,BOOL v,int t,BOOL h,double sec){return MediaSourceOpenAtAbsoluteCancelable(p,v,t,h,sec,NULL,NULL);}
MediaSource *MediaSourceOpen(const char*p,BOOL v,int t,BOOL h,double sec){return MediaSourceOpenAtAbsolute(p,v,t,h,sec);}
static int videoSample(MediaSource*s,const IPCPacket*h,CMSampleBufferRef*out){
    if(h->planes!=2||!h->width||!h->height||h->width>8192||h->height>8192)return -1;
    /* R-I02 transport fix: accept the same biplanar formats the unified
       renderer consumes (4:2:0 8/10-bit and 4:2:2 / 4:4:4 10-bit). ProRes
       10-bit hardware frames arrive as full-height 4:2:2 (x422). */
    if(h->format!=kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange&&h->format!=kCVPixelFormatType_420YpCbCr8BiPlanarFullRange
       &&h->format!=kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange&&h->format!=kCVPixelFormatType_420YpCbCr10BiPlanarFullRange
       &&h->format!=kCVPixelFormatType_422YpCbCr10BiPlanarVideoRange&&h->format!=kCVPixelFormatType_422YpCbCr10BiPlanarFullRange
       &&h->format!=kCVPixelFormatType_444YpCbCr10BiPlanarVideoRange&&h->format!=kCVPixelFormatType_444YpCbCr10BiPlanarFullRange)return -1;
    if(h->bytes!=(uint64_t)h->rows[0]*h->rowBytes[0]+(uint64_t)h->rows[1]*h->rowBytes[1])return -1;
    NSDictionary*attrs=@{(id)kCVPixelBufferIOSurfacePropertiesKey:@{},(id)kCVPixelBufferMetalCompatibilityKey:@YES};
    CVPixelBufferRef v=NULL;if(CVPixelBufferCreate(kCFAllocatorDefault,h->width,h->height,h->format,(__bridge CFDictionaryRef)attrs,&v))return -1;
    if(CVPixelBufferLockBaseAddress(v,0)){CVPixelBufferRelease(v);return -1;}
    int rc=0;size_t offset=0;
    for(int i=0;i<2&&!rc;i++){
        size_t pitch=CVPixelBufferGetBytesPerRowOfPlane(v,i);
        if(h->rows[i]!=CVPixelBufferGetHeightOfPlane(v,i)||h->rowBytes[i]>pitch||!h->rowBytes[i]){rc=-1;break;}
        uint8_t*base=CVPixelBufferGetBaseAddressOfPlane(v,i);
        for(uint32_t row=0;row<h->rows[i];row++){memcpy(base+row*pitch,s->shared+offset,h->rowBytes[i]);offset+=h->rowBytes[i];}
    }
    CVPixelBufferUnlockBaseAddress(v,0);
    CMVideoFormatDescriptionRef fmt=NULL;
    if(!rc)rc=CMVideoFormatDescriptionCreateForImageBuffer(kCFAllocatorDefault,v,&fmt);
    if(!rc){CMSampleTimingInfo timing={h->duration,h->pts,kCMTimeInvalid};rc=CMSampleBufferCreateReadyWithImageBuffer(kCFAllocatorDefault,v,fmt,&timing,out);}
    if(fmt)CFRelease(fmt);CVPixelBufferRelease(v);return rc?-1:1;
}
static int audioSample(MediaSource*s,const IPCPacket*h,CMSampleBufferRef*out){
    if(!h->samples||h->bytes!=(uint64_t)h->samples*8||h->audio.mFormatID!=kAudioFormatLinearPCM||h->audio.mChannelsPerFrame!=2||h->audio.mBytesPerFrame!=8||!isfinite(h->audio.mSampleRate)||h->audio.mSampleRate<=0){fprintf(stderr,"IPC_AUDIO_HEADER samples=%u bytes=%llu format=%u channels=%u stride=%u rate=%f\n",h->samples,h->bytes,h->audio.mFormatID,h->audio.mChannelsPerFrame,h->audio.mBytesPerFrame,h->audio.mSampleRate);return -1;}
    CMBlockBufferRef b=NULL;CMAudioFormatDescriptionRef f=NULL;
    int rc=CMBlockBufferCreateWithMemoryBlock(kCFAllocatorDefault,NULL,(size_t)h->bytes,kCFAllocatorDefault,NULL,0,(size_t)h->bytes,0,&b);
    void *data=malloc((size_t)h->bytes);
    if(!data)rc=-1;
    if(!rc)memcpy(data,s->shared,(size_t)h->bytes);
    if(!rc)rc=CMBlockBufferReplaceDataBytes(data,b,0,(size_t)h->bytes);
    free(data);
    if(!rc)rc=CMAudioFormatDescriptionCreate(kCFAllocatorDefault,&h->audio,0,NULL,0,NULL,NULL,&f);
    if(!rc){CMSampleTimingInfo timing={CMTimeMake(1,(int32_t)h->audio.mSampleRate),h->pts,kCMTimeInvalid};size_t sampleSize=8;rc=CMSampleBufferCreateReady(kCFAllocatorDefault,b,f,h->samples,1,&timing,1,&sampleSize,out);}
    if(rc)fprintf(stderr,"IPC_AUDIO_RECONSTRUCT rc=%d samples=%u bytes=%llu rate=%f flags=%u\n",rc,h->samples,h->bytes,h->audio.mSampleRate,h->audio.mFormatFlags);
    if(b)CFRelease(b);if(f)CFRelease(f);return rc?-1:1;
}
int MediaSourceNext(MediaSource*s,CMSampleBufferRef*out){
    *out=NULL;uint8_t cmd=1;IPCPacket h;
    if(ipcWrite(s->request,&cmd,1)||readPacket(s,&h))return -1;
    if(h.result!=1)return h.result==0?0:-1;
    if(!CMTIME_IS_NUMERIC(h.pts)||h.kind!=(s->video?1:2))return -1;
    int rc=s->video?videoSample(s,&h,out):audioSample(s,&h,out);
    if(rc<0)snprintf(s->error,sizeof s->error,"invalid or interrupted IPC sample");
    return rc;
}
MediaSourceStats MediaSourceGetStats(MediaSource*s){return s?s->stats:(MediaSourceStats){0};}
const char*MediaSourceError(MediaSource*s){return s?s->error:"source unavailable";}

int MediaSourceProcessID(MediaSource*s){return s?(int)s->child:-1;}
