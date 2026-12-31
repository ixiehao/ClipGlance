#include "CMPV.h"
#include <stdio.h>
#include <stdlib.h>
#include <math.h>
#include <time.h>
#include <unistd.h>
static double now(void){struct timespec t;clock_gettime(CLOCK_MONOTONIC,&t);return t.tv_sec+t.tv_nsec/1e9;}
static int waitFrame(NFPMPV*s,double target,int checkTarget){
    int restarted=0,drawn=0;
    double deadline=now()+10;
    while(now()<deadline){
        int r=0,e=0,rc=nfp_mpv_pump(s,&r,&e);
        if(rc<0||e)return -1;
        restarted|=r;drawn|=rc>0;
        double t=-1;
        if(restarted&&drawn&&!nfp_mpv_number(s,"time-pos",&t)&&(!checkTarget||fabs(t-target)<.00051))return 0;
        usleep(2000);
    }
    return -1;
}
int main(int argc,char**argv){
    if(argc!=4)return 2;
    char *end=NULL;
    double target=strtod(argv[3],&end);
    if(end==argv[3]||*end||!isfinite(target))return 2;
    NFPMPV*s=nfp_mpv_create_absolute_seek(argv[1],320,180);
    if(!s)return 3;
    int rc=4;
    if(!nfp_mpv_command(s,"loadfile",argv[2],NULL)&&!waitFrame(s,0,0)&&!nfp_mpv_command(s,"seek",argv[3],"absolute+exact")&&!waitFrame(s,target,1)){
        double pos=-1;nfp_mpv_number(s,"time-pos",&pos);
        fprintf(stderr,"SEEK pid=%d target=%.9f pos=%.9f\n",getpid(),target,pos);
        rc=fwrite(nfp_mpv_pixels(s),1,320*180*4,stdout)==320*180*4?0:5;
    }
    nfp_mpv_destroy(s);return rc;
}
