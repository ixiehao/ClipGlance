#import "MediaIPC.h"
#include <fcntl.h>
#include <sys/mman.h>
static unsigned char *shared;
#include <stdlib.h>
static IPCPacket packet(MediaSource *s,int result,uint32_t kind){
    IPCPacket h={0};h.magic=IPC_MAGIC;h.result=result;h.kind=kind;
    if(s){h.stats=MediaSourceGetStats(s);snprintf(h.error,sizeof h.error,"%s",MediaSourceError(s));}
    return h;
}
static int emit(MediaSource*s,CMSampleBufferRef b,BOOL video){
    IPCPacket h=packet(s,1,video?1:2);
    h.pts=CMSampleBufferGetPresentationTimeStamp(b);
    h.duration=CMSampleBufferGetDuration(b);
    if(video){
        CVPixelBufferRef v=CMSampleBufferGetImageBuffer(b);
        if(!v||CVPixelBufferGetPlaneCount(v)!=2)return -1;
        h.width=(uint32_t)CVPixelBufferGetWidth(v);h.height=(uint32_t)CVPixelBufferGetHeight(v);
        h.format=CVPixelBufferGetPixelFormatType(v);h.planes=2;
        if(h.width==0||h.height==0||h.width>8192||h.height>8192)return -1;
        // R-I02 transport fix: copy each plane at its real geometry. Ten-bit
        // biplanar formats store 16-bit luma samples and 16-bit Cb/Cr pairs
        // on plane 1 (32 bits per chroma texel); eight-bit formats use half
        // that. 4:2:2 (x422/xf22) keeps full-height chroma, 4:4:4 keeps full
        // chroma width, so the row size must come from the plane itself
        // instead of assuming 4:2:0.
        BOOL tenBit=h.format==kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange||h.format==kCVPixelFormatType_420YpCbCr10BiPlanarFullRange||
                    h.format==kCVPixelFormatType_422YpCbCr10BiPlanarVideoRange||h.format==kCVPixelFormatType_422YpCbCr10BiPlanarFullRange||
                    h.format==kCVPixelFormatType_444YpCbCr10BiPlanarVideoRange||h.format==kCVPixelFormatType_444YpCbCr10BiPlanarFullRange;
        h.rowBytes[0]=CVPixelBufferGetWidthOfPlane(v,0)*(tenBit?2:1);
        h.rowBytes[1]=CVPixelBufferGetWidthOfPlane(v,1)*(tenBit?4:2);
        for(int i=0;i<2;i++){
            h.rows[i]=(uint32_t)CVPixelBufferGetHeightOfPlane(v,i);
            if(!h.rows[i]||!h.rowBytes[i]||h.rowBytes[i]>CVPixelBufferGetBytesPerRowOfPlane(v,i))return -1;
            h.bytes+=(uint64_t)h.rows[i]*h.rowBytes[i];
        }
        if(h.bytes>IPC_LIMIT||CVPixelBufferLockBaseAddress(v,kCVPixelBufferLock_ReadOnly))return -1;
        int rc=0;size_t offset=0;
        for(int i=0;i<2&&!rc;i++){
            const uint8_t *base=CVPixelBufferGetBaseAddressOfPlane(v,i);
            size_t pitch=CVPixelBufferGetBytesPerRowOfPlane(v,i);
            for(uint32_t row=0;row<h.rows[i];row++){memcpy(shared+offset,base+row*pitch,h.rowBytes[i]);offset+=h.rowBytes[i];}
        }
        CVPixelBufferUnlockBaseAddress(v,kCVPixelBufferLock_ReadOnly);
        return ipcWrite(STDOUT_FILENO,&h,sizeof h);
    }
    CMBlockBufferRef block=CMSampleBufferGetDataBuffer(b);
    const AudioStreamBasicDescription *asbd=CMAudioFormatDescriptionGetStreamBasicDescription(CMSampleBufferGetFormatDescription(b));
    if(!block||!asbd)return -1;
    h.audio=*asbd;h.samples=(uint32_t)CMSampleBufferGetNumSamples(b);h.bytes=CMBlockBufferGetDataLength(block);
    if(!h.bytes||h.bytes>IPC_LIMIT)return -1;
    void *bytes=malloc((size_t)h.bytes);
    if(!bytes)return -1;
    int rc=CMBlockBufferCopyDataBytes(block,0,(size_t)h.bytes,bytes);
    if(!rc){memcpy(shared,bytes,(size_t)h.bytes);rc=ipcWrite(STDOUT_FILENO,&h,sizeof h);}
    free(bytes);return rc;
}
int main(int argc,char **argv){
    @autoreleasepool {
        if(argc!=6)return 2;
        const char *fdText=getenv("NFP_SHARED_FD");
        if(!fdText)return 2;
        int sharedFD=atoi(fdText);
        if(sharedFD<3)return 2;
        shared=mmap(NULL,IPC_LIMIT,PROT_READ|PROT_WRITE,MAP_SHARED,sharedFD,0);
        close(sharedFD);
        if(shared==MAP_FAILED){perror("IPC_SHARED_MMAP");return 2;}
        fcntl(STDOUT_FILENO,F_SETNOSIGPIPE,1);
        BOOL video=atoi(argv[2]);MediaSource*s=MediaSourceOpenAtAbsolute(argv[1],video,atoi(argv[3]),atoi(argv[4]),strtod(argv[5],NULL));
        IPCPacket hello=packet(s,s?1:-1,0);
        if(ipcWrite(STDOUT_FILENO,&hello,sizeof hello)||!s){if(s)MediaSourceClose(s);return 2;}
        uint8_t cmd;int exitCode=0;uint64_t delivered=0;
        while(read(STDIN_FILENO,&cmd,1)==1&&cmd==1){
            @autoreleasepool {
                CMSampleBufferRef b=NULL;int rc=MediaSourceNext(s,&b);
                if(rc==1){int sent=emit(s,b,video);CFRelease(b);if(sent){exitCode=3;break;}delivered++;}
                else{IPCPacket h=packet(s,rc,0);if(ipcWrite(STDOUT_FILENO,&h,sizeof h))exitCode=3;break;}
            }
        }
        fprintf(stderr,"IPC_WORKER_END pid=%d track=%s delivered=%llu rc=%d\n",getpid(),video?"video":"audio",delivered,exitCode);
        MediaSourceClose(s);return exitCode;
    }
}
