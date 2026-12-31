#import <AppKit/AppKit.h>
#import <CoreMedia/CoreMedia.h>
#include <math.h>
#include <mach-o/dyld.h>
#include <limits.h>
#include <signal.h>
#include <unistd.h>
extern void *g0_coordinator_create(void*,const char*,double,int,const char*,int,int,double,const char*);
extern int g0_coordinator_poll(void*,double*,uint64_t*,uint64_t*,uint64_t*);
extern int g0_coordinator_seek(void*,double);
extern int g0_coordinator_worker_pids(void*,int*,int*);
extern int g0_coordinator_generation(void*);
extern double g0_coordinator_start(void*);
extern void g0_coordinator_destroy(void*);
static int killWorker(void*c,int video){
    int audio=-1,vid=-1;
    if(g0_coordinator_worker_pids(c,&audio,&vid))return -1;
    int pid=video?vid:audio;
    return pid>0&&kill(pid,SIGKILL)==0?0:-1;
}
static int runtimeRootFromSelf(char out[PATH_MAX]){
    char exe[PATH_MAX];uint32_t len=sizeof exe;
    if(_NSGetExecutablePath(exe,&len))return -1;
    char resolved[PATH_MAX];if(!realpath(exe,resolved))return -1;
    char*slash=strrchr(resolved,'/');if(!slash)return -1;*slash=0; /* bin */
    slash=strrchr(resolved,'/');if(!slash)return -1;*slash=0; /* root */
    if(strlen(resolved)>=PATH_MAX)return -1;
    strcpy(out,resolved);return 0;
}
static double now(void){return CMTimeGetSeconds(CMClockGetTime(CMClockGetHostTimeClock()));}
int main(int argc,const char*argv[]){
 @autoreleasepool{
    if(argc!=4)return 2;
    NSApplication*app=NSApplication.sharedApplication;[app setActivationPolicy:NSApplicationActivationPolicyAccessory];
    int index=atoi(argv[3]);if(index<0||index>=NSScreen.screens.count)return 2;
    NSScreen*screen=NSScreen.screens[index];NSRect sf=screen.visibleFrame;
    NSWindow*w=[[NSWindow alloc]initWithContentRect:NSMakeRect(NSMinX(sf)+20,NSMaxY(sf)-420,640,360) styleMask:NSWindowStyleMaskBorderless backing:NSBackingStoreBuffered defer:NO screen:nil];
    w.releasedWhenClosed=NO;w.level=NSFloatingWindowLevel;
    NSView*v=[[NSView alloc]initWithFrame:NSMakeRect(0,0,640,360)];w.contentView=v;[w orderFrontRegardless];
    if(!w.screen||![w.screen.deviceDescription[@"NSScreenNumber"] isEqual:screen.deviceDescription[@"NSScreenNumber"]])return 2;
    printf("SCREEN %s %ld\n",screen.localizedName.UTF8String,(long)screen.maximumFramesPerSecond);fflush(stdout);
    char runtimeRoot[PATH_MAX];
    if(runtimeRootFromSelf(runtimeRoot))return 2;
    printf("RUNTIME_ROOT %s\n",runtimeRoot);fflush(stdout);
    void*c=g0_coordinator_create((__bridge void*)v,argv[1],0,0,argv[2],0,1,INFINITY,runtimeRoot);if(!c)return 2;
    __block int announced=0,action=0;__block double start=0;
    [NSTimer scheduledTimerWithTimeInterval:.005 repeats:YES block:^(NSTimer*t){
        double pos=0;uint64_t f=0,h=0,d=0;
        int status=g0_coordinator_poll(c,&pos,&f,&h,&d);
        if(status<0){printf("TEST_FAIL status=%d action=%d\n",status,action);fflush(stdout);[t invalidate];g0_coordinator_destroy(c);exit(3);}
        int gen=g0_coordinator_generation(c);
        if(status>=2&&gen!=announced){
            announced=gen;start=g0_coordinator_start(c);
            printf("TEST_SEGMENT %d %.9f %.9f\n",gen,pos,start);fflush(stdout);
        }
        if(status<2||announced!=gen)return;
        double elapsed=now()-start;
        if(action==0&&gen==1&&elapsed>=2.4){
            printf("TEST_SEEK rc=%d\n",g0_coordinator_seek(c,4.0));fflush(stdout);action=1;
        }else if(action==1&&gen==2&&elapsed>=2.4){
            int audio=-1,vid=-1;g0_coordinator_worker_pids(c,&audio,&vid);
            printf("TEST_KILL_AUDIO pid=%d rc=%d\n",audio,killWorker(c,0));fflush(stdout);action=2;
        }else if(action==2&&gen==3&&elapsed>=2.4){
            int audio=-1,vid=-1;g0_coordinator_worker_pids(c,&audio,&vid);
            printf("TEST_KILL_VIDEO pid=%d rc=%d\n",vid,killWorker(c,1));fflush(stdout);action=3;
        }else if(action==3&&gen==4&&elapsed>=2.4){
            printf("TEST_DONE gen=%d presented=%llu hw=%llu dropped=%llu\n",gen,f,h,d);fflush(stdout);
            [t invalidate];g0_coordinator_destroy(c);
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW,500*NSEC_PER_MSEC),dispatch_get_main_queue(),^{[w orderOut:nil];exit(0);});
        }
    }];
    [app run];
 }return 2;
}
