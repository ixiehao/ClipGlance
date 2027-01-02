#include "CMPV.h"
#include <dlfcn.h>
#include <stdlib.h>
#include <string.h>
#include <stdio.h>
#include <math.h>
#include <mach/mach_time.h>
// Public libmpv client/render ABI, verified against v0.41.0. No link-time dependency.
typedef struct {int event_id,error;uint64_t reply_userdata;void *data;} Event;
typedef struct {int type;void *data;} Param;
typedef struct {uint64_t flags;int64_t target_time;} FrameInfo;
struct NFPMPV {
    void *library,*handle,*render;uint8_t *pixels;int size[2];size_t stride;
    void *(*create)(void);int (*initialize)(void *);int (*option)(void *,const char *,const char *);
    int (*command)(void *,const char **);Event *(*wait_event)(void *,double);int (*get_property)(void *,const char *,int,void *);
    char *(*get_string)(void *,const char *);void (*free_string)(void *);
    int (*context_create)(void **,void *,Param *);uint64_t (*update)(void *);int (*draw)(void *,Param *);
    void (*context_free)(void *);void (*terminate)(void *);
    int (*get_info)(void *,Param);int64_t (*clock_ns)(void *);
};
void nfp_mpv_destroy(NFPMPV *p){if(!p)return;if(p->render&&p->context_free)p->context_free(p->render);if(p->handle&&p->terminate)p->terminate(p->handle);free(p->pixels);if(p->library)dlclose(p->library);free(p);}
#define SYM(field,name) do { *(void **)(&p->field)=dlsym(p->library,name);if(!p->field)goto fail; }while(0)
static NFPMPV *create_mpv(const char *library,const char *audio_output,const char *audio_device,const char *hardware,const char *aid,double audio_delay,int width,int height,int absolute_seek){
    if(!library||width<=0||height<=0||width>8192||height>8192||!isfinite(audio_delay)||fabs(audio_delay)>1)return NULL;
    NFPMPV *p=calloc(1,sizeof(*p));if(!p)return NULL;p->library=dlopen(library,RTLD_LOCAL|RTLD_NOW);if(!p->library){fprintf(stderr,"libmpv load: %s\n",dlerror());goto fail;}
    SYM(create,"mpv_create");SYM(initialize,"mpv_initialize");SYM(option,"mpv_set_option_string");SYM(command,"mpv_command");SYM(wait_event,"mpv_wait_event");SYM(get_property,"mpv_get_property");SYM(get_string,"mpv_get_property_string");SYM(free_string,"mpv_free");SYM(context_create,"mpv_render_context_create");SYM(update,"mpv_render_context_update");SYM(draw,"mpv_render_context_render");SYM(context_free,"mpv_render_context_free");SYM(terminate,"mpv_terminate_destroy");SYM(get_info,"mpv_render_context_get_info");SYM(clock_ns,"mpv_get_time_ns");
    p->handle=p->create();if(!p->handle)goto fail;
    const char *options[][2]={{"config","no"},{"load-scripts","no"},{"ytdl","no"},{"audio-file-auto","no"},{"sub-auto","no"},{"ao",audio_output?audio_output:"null"},{"vo","libmpv"},{"pause","yes"},{"keep-open","yes"},{"hwdec",hardware?hardware:"no"},{"hwdec-codecs","all"},{"hr-seek","yes"},{"hr-seek-framedrop","no"},{"hr-seek-demuxer-offset","2"},{"osd-level","0"},{"sub-visibility","no"},{"input-default-bindings","no"},{"cache","no"},{"audio-display","no"},{"initial-audio-sync","yes"},{"video-sync","audio"}};
    for(size_t i=0;i<sizeof(options)/sizeof(options[0]);i++){
        int rc=p->option(p->handle,options[i][0],options[i][1]);
        // This isolated runtime is built without either scripting engine.
        // Those two switches are absent in that build; all other errors fail.
        if(rc==-5&&(!strcmp(options[i][0],"load-scripts")||!strcmp(options[i][0],"ytdl")))continue;
        if(rc<0)goto fail;
    }
    char delay[64];snprintf(delay,sizeof(delay),"%.9f",audio_delay);if(p->option(p->handle,"audio-delay",delay)<0)goto fail;
    if(aid&&p->option(p->handle,"aid",aid)<0)goto fail;if(audio_device&&p->option(p->handle,"audio-device",audio_device)<0)goto fail;
    if(absolute_seek && p->option(p->handle,"rebase-start-time","no")<0)goto fail;
    if(p->initialize(p->handle)<0)goto fail;
    char api[]="sw";Param setup[]={{1,api},{0,NULL}};if(p->context_create(&p->render,p->handle,setup)<0)goto fail;
    p->size[0]=width;p->size[1]=height;p->stride=(size_t)width*4;if(posix_memalign((void **)&p->pixels,64,p->stride*height))goto fail;memset(p->pixels,0,p->stride*height);return p;
fail:nfp_mpv_destroy(p);return NULL;
}
NFPMPV *nfp_mpv_create(const char *library,const char *audio_output,const char *audio_device,const char *hardware,const char *aid,double audio_delay,int width,int height){
    return create_mpv(library,audio_output,audio_device,hardware,aid,audio_delay,width,height,0);
}
NFPMPV *nfp_mpv_create_absolute_seek(const char *library,int width,int height){
    return create_mpv(library,"null",NULL,"no",NULL,0,width,height,1);
}
int nfp_mpv_command(NFPMPV *p,const char *a,const char *b,const char *c){if(!p||!a)return -1;const char *args[]={a,b,c,NULL};return p->command(p->handle,args);}
static uint64_t host_ns(void){
    mach_timebase_info_data_t tb;mach_timebase_info(&tb);
    return (uint64_t)(((__uint128_t)mach_absolute_time()*tb.numer)/tb.denom);
}
static int draw_frame(NFPMPV *p,int size[2],size_t *stride,uint8_t *pixels,int scheduled){
    char fmt[]="rgb0";int no_block=0;
    Param draw[]={{17,size},{18,fmt},{19,stride},{20,pixels},{scheduled?12:0,&no_block},{0,NULL}};
    return p->draw(p->render,draw);
}

int nfp_mpv_resize(NFPMPV *p,int width,int height){
    if(!p||width<=0||height<=0||width>8192||height>8192)return -1;
    if(p->size[0]==width&&p->size[1]==height)return 0;
    int size[2]={width,height};size_t stride=(size_t)width*4;
    uint8_t *pixels=NULL;
    if(posix_memalign((void **)&pixels,64,stride*height))return -1;
    /* Redraw the same decoded frame at its natural fitted aspect. A failure
     * leaves the original buffer and dimensions valid. */
    if(draw_frame(p,size,&stride,pixels,0)<0){free(pixels);return -1;}
    free(p->pixels);p->pixels=pixels;p->size[0]=width;p->size[1]=height;p->stride=stride;
    return 0;
}
static int pump(NFPMPV *p,int *restart,int *ended,uint64_t *target){
    if(!p)return -1;
    *restart=0;*ended=0;if(target)*target=0;
    Event *e;
    while((e=p->wait_event(p->handle,0))&&e->event_id){if(e->event_id==21)*restart=1;if(e->event_id==7)*ended=1;}
    if(!(p->update(p->render)&1))return 0;
    if(target){
        FrameInfo info={0};
        if(p->get_info(p->render,(Param){11,&info})>=0){
            uint64_t now=host_ns();
            int64_t delta=info.target_time-p->clock_ns(p->handle);
            // Fixed v0.41.0 library verified to expose nanoseconds here.
            if(info.target_time>0&&llabs(delta)<500000000)*target=(uint64_t)((int64_t)now+delta);
        }
    }
    return draw_frame(p,p->size,&p->stride,p->pixels,target!=NULL)<0?-1:1;
}
int nfp_mpv_pump(NFPMPV *p,int *restart,int *ended){return pump(p,restart,ended,NULL);}
int nfp_mpv_pump_scheduled(NFPMPV *p,int *restart,int *ended,uint64_t *target){return pump(p,restart,ended,target);}
int nfp_mpv_number(NFPMPV *p,const char *key,double *v){return p?p->get_property(p->handle,key,5,v):-1;}
int nfp_mpv_string(NFPMPV *p,const char *key,char *out,size_t capacity){if(!p||!capacity)return -1;char *s=p->get_string(p->handle,key);if(!s)return -1;snprintf(out,capacity,"%s",s);p->free_string(s);return 0;}
const uint8_t *nfp_mpv_pixels(NFPMPV *p){return p?p->pixels:NULL;}

#ifndef NFP_CMPV_MPV_ONLY
NFPMPV *nfp_mpv_create_trusted(NFPTrustedRuntime *runtime,const char *audio_output,const char *audio_device,const char *hardware,const char *aid,double audio_delay,int width,int height){
    if(!runtime)return NULL;
    const char *library=nfp_trusted_path(runtime,"runtime/lib/libmpv.2.dylib");
    return library?nfp_mpv_create(library,audio_output,audio_device,hardware,aid,audio_delay,width,height):NULL;
}

struct NFPUnified {
    void *library,*session;
    NFPTrustedRuntime *runtime;
    int (*poll)(void*,double*,uint64_t*,uint64_t*,uint64_t*);
    double (*destroy)(void*);
    double (*destroy_async)(void*,void(*)(void*),void*);
    int (*seek)(void*,double);
    int (*generation)(void*);
    int (*worker_pids)(void*,int*,int*);
    int (*diagnostics)(void*,char*,size_t);
};
NFPUnified *nfp_unified_create_trusted(NFPTrustedRuntime *runtime,void *view,const char *path,double absoluteStart,int track,
                                       const char *uid,double audioOffset,double videoOffset,int mute,int requireHardware){
    if(!runtime||!view||!path)return NULL;
    const char *library=nfp_trusted_path(runtime,"bin/libG0Coordinator.dylib");
    const char *runtimeRoot=nfp_trusted_snapshot(runtime);
    if(!library||!runtimeRoot)return NULL;
    NFPUnified *p=calloc(1,sizeof(*p));if(!p)return NULL;p->runtime=runtime;
    // A closing UI releases immediately, while decoder workers finish on a
    // private lifecycle queue. NODELETE keeps the optional dylib's code valid
    // until all worker callbacks have returned, without leaking dlopen counts.
    p->library=dlopen(library,RTLD_NOW|RTLD_LOCAL|RTLD_NODELETE);
    if(!p->library){free(p);return NULL;}
    void *(*create)(void*,const char*,double,int,const char*,double,double,int,int,const char*)=NULL;
    *(void **)(&create)=dlsym(p->library,"g0_host_coordinator_create");
    *(void **)(&p->poll)=dlsym(p->library,"g0_coordinator_poll");
    *(void **)(&p->destroy)=dlsym(p->library,"g0_host_coordinator_destroy");
    *(void **)(&p->destroy_async)=dlsym(p->library,"g0_host_coordinator_destroy_async");
    *(void **)(&p->seek)=dlsym(p->library,"g0_coordinator_seek");
    *(void **)(&p->worker_pids)=dlsym(p->library,"g0_host_coordinator_worker_pids");
    *(void **)(&p->generation)=dlsym(p->library,"g0_coordinator_generation");
    *(void **)(&p->diagnostics)=dlsym(p->library,"g0_host_coordinator_diagnostics");
    if(!create||!p->poll||!p->destroy||!p->seek||!p->worker_pids||!p->generation)goto fail;
    p->session=create(view,path,absoluteStart,track,uid,audioOffset,videoOffset,mute,requireHardware,runtimeRoot);
    if(!p->session)goto fail;
    if(p->destroy_async)nfp_trusted_retain(runtime);
    return p;
fail:dlclose(p->library);free(p);return NULL;
}
int nfp_unified_poll(NFPUnified *p,double*t,uint64_t*presented,uint64_t*hardware,uint64_t*dropped){
    return p?p->poll(p->session,t,presented,hardware,dropped):-1;
}
static void release_unified_runtime(void *runtime){nfp_trusted_close(runtime);}
double nfp_unified_destroy(NFPUnified *p){
    if(!p)return NAN;
    double t=p->destroy_async?p->destroy_async(p->session,release_unified_runtime,p->runtime):p->destroy(p->session);
    dlclose(p->library);free(p);return t;
}
int nfp_unified_seek(NFPUnified*p,double target){return p?p->seek(p->session,target):-1;}
int nfp_unified_generation(NFPUnified*p){return p?p->generation(p->session):0;}
int nfp_unified_worker_pids(NFPUnified*p,int*audioPid,int*videoPid){return p&&p->worker_pids?p->worker_pids(p->session,audioPid,videoPid):-1;}
int nfp_unified_diagnostics(NFPUnified*p,char*out,size_t cap){if(!p||!out||!cap)return -1;if(!p->diagnostics){out[0]=0;return -1;}return p->diagnostics(p->session,out,cap);}
#endif
