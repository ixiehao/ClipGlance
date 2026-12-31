#import "MediaSource.h"
#include <AudioToolbox/AudioToolbox.h>
#include <errno.h>
#include <time.h>
#include <poll.h>
#include <unistd.h>
#include <stdint.h>
#include <string.h>
#define IPC_MAGIC 0x4e465031u
#define IPC_LIMIT (128u*1024u*1024u)
typedef struct {
    uint32_t magic, kind;
    int32_t result;
    MediaSourceStats stats;
    CMTime pts, duration;
    AudioStreamBasicDescription audio;
    uint32_t width,height,format,planes,rows[2],rowBytes[2],samples;
    uint64_t bytes;
    char error[256];
} IPCPacket;
static int ipcRead(int fd,void *data,size_t size,int(*cancel)(void*),void *opaque){
    uint8_t *p=data;
    struct timespec start,now;
    if(clock_gettime(CLOCK_MONOTONIC,&start))return -1;
    while(size){
        if(clock_gettime(CLOCK_MONOTONIC,&now)||now.tv_sec-start.tv_sec>=10)return -1;
        if(cancel&&cancel(opaque))return -1;
        struct pollfd f={fd,POLLIN,0};
        int ready=poll(&f,1,100);
        if(ready<0&&errno==EINTR)continue;
        if(ready<0)return -1;
        if(!ready)continue;
        ssize_t n=read(fd,p,size);
        if(n<0&&errno==EINTR)continue;
        if(n<=0)return -1;
        p+=n;size-=n;
    }
    return 0;
}
static int ipcWrite(int fd,const void *data,size_t size){
    const uint8_t *p=data;
    struct timespec start,now;
    if(clock_gettime(CLOCK_MONOTONIC,&start))return -1;
    while(size){
        if(clock_gettime(CLOCK_MONOTONIC,&now)||now.tv_sec-start.tv_sec>=10)return -1;
        ssize_t n=write(fd,p,size);
        if(n<0&&errno==EINTR)continue;
        if(n<=0)return -1;
        p+=n;size-=n;
    }
    return 0;
}
