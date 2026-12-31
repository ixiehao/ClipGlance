@interface StreamFeed : NSObject{
@public
    MediaSource *source;
    id<AVQueuedSampleBufferRendering> renderer;
    AVSampleBufferRenderSynchronizer *sync;
    G0TimeMap *clockMap;
    _Atomic double latestSourceEnd;
    dispatch_queue_t queue;
    _Atomic BOOL stop,failed,eof;
    _Atomic uint64_t enqueued,blocked;
    _Atomic double latestEnd;
    _Atomic double minimumLead;
    _Atomic uint64_t lowLead;
    MediaSourceStats stats;
    double maxAhead;
    BOOL video;
    double outputOffset;
    NSCondition *condition;
    NSMutableArray *prefetch;
    _Atomic BOOL decoderEOF;
    _Atomic uint64_t peakQueued,queueStarvation;
    _Atomic uint64_t interruptions,autoFlushes,recoveries,recoveryFailures,replayBuffers;
    _Atomic BOOL flushRequested;
    NSMutableArray *submittedHistory;
    NSMutableArray *recoveryQueue;
    id flushObserver;
}
-(void)startWithGroup:(dispatch_group_t)group;
-(MediaSourceStats)currentStats;
@end
@implementation StreamFeed
-(MediaSourceStats)currentStats{@synchronized(self){return stats;}}
-(void)startWithGroup:(dispatch_group_t)group{
    queue=dispatch_queue_create(video?"g0.video.decode":"g0.audio.decode",dispatch_queue_attr_make_with_qos_class(DISPATCH_QUEUE_SERIAL,QOS_CLASS_USER_INITIATED,0));
    atomic_store(&minimumLead,DBL_MAX);
    condition=[NSCondition new];prefetch=[NSMutableArray new];submittedHistory=[NSMutableArray new];recoveryQueue=[NSMutableArray new];
    if(!video){
        __weak StreamFeed*weakSelf=self;
        flushObserver=[NSNotificationCenter.defaultCenter addObserverForName:AVSampleBufferAudioRendererWasFlushedAutomaticallyNotification object:renderer queue:nil usingBlock:^(NSNotification*n){
            StreamFeed*strong=weakSelf;if(!strong||atomic_load(&strong->stop))return;
            atomic_fetch_add(&strong->autoFlushes,1);atomic_store(&strong->flushRequested,YES);
        }];
    }
    dispatch_queue_t decoding=dispatch_queue_create(video?"g0.video.prefetch":"g0.audio.prefetch",dispatch_queue_attr_make_with_qos_class(DISPATCH_QUEUE_SERIAL,QOS_CLASS_USER_INITIATED,0));
    NSUInteger limit=video?10:32;
    dispatch_group_async(group,decoding,^{
        while(!atomic_load(&self->stop)){
            @autoreleasepool{
                [self->condition lock];
                if(self->prefetch.count>=limit){[self->condition waitUntilDate:[NSDate dateWithTimeIntervalSinceNow:.02]];[self->condition unlock];continue;}
                [self->condition unlock];
                CMSampleBufferRef next=NULL;int rc=MediaSourceNext(self->source,&next);
                if(rc<0){fprintf(stderr,"FEED_ERROR %s %s\n",self->video?"video":"audio",MediaSourceError(self->source));atomic_store(&self->failed,YES);break;}
                if(!rc){atomic_store(&self->decoderEOF,YES);break;}
                @synchronized(self){self->stats=MediaSourceGetStats(self->source);}
                [self->condition lock];[self->prefetch addObject:(__bridge id)next];CFRelease(next);
                NSUInteger count=self->prefetch.count;uint64_t previous=atomic_load(&self->peakQueued);
                while(count>previous&&!atomic_compare_exchange_weak(&self->peakQueued,&previous,count)){}
                [self->condition signal];[self->condition unlock];
            }
        }
        @synchronized(self){self->stats=MediaSourceGetStats(self->source);}
    });
    dispatch_group_async(group,queue,^{
        double heartbeat=hostSeconds();
        while(!atomic_load(&self->stop)){
            @autoreleasepool{
                double current=CMTimeGetSeconds(self->sync.currentTime);
                double now=hostSeconds(),gap=now-heartbeat;heartbeat=now;
                BOOL interrupted=!self->video&&self->sync.rate>0&&gap>.030&&atomic_load(&self->enqueued)>0;
                BOOL automatic=atomic_exchange(&self->flushRequested,NO);
                if(interrupted||automatic){
                    if(interrupted)atomic_fetch_add(&self->interruptions,1);
                    AVSampleBufferAudioRenderer*actualRenderer=(AVSampleBufferAudioRenderer*)self->renderer;
                    BOOL originalMute=actualRenderer.muted;
                    // Mute only this renderer as soon as the feeder returns
                    // from the interruption; the synchronous hardware flush
                    // can otherwise allow a stale tail to leak while blocking.
                    actualRenderer.muted=YES;
                    double muteHost=hostSeconds();
                    double oldEnd=atomic_load(&self->latestEnd);
                    // The clock continues on its original timeline. Flush stale
                    // PCM and resume exclusively at an unplayed packet boundary
                    // in the future, rather than submitting delayed tone tails.
                    double cutoff=current+.035;
                    NSMutableArray*replay=[NSMutableArray new];
                    for(id entry in [self->submittedHistory arrayByAddingObjectsFromArray:self->recoveryQueue]){
                        CMSampleBufferRef b=(__bridge CMSampleBufferRef)entry;
                        if(CMTimeGetSeconds(CMSampleBufferGetPresentationTimeStamp(b))>=cutoff)[replay addObject:entry];
                    }
                    if(replay.count){
                        [self->renderer flush];
                        // A hardware flush can block for several callbacks.
                        // Re-evaluate using the current master clock after it
                        // returns, and never classify our own flush as a
                        // second process scheduling interruption.
                        current=CMTimeGetSeconds(self->sync.currentTime);
                        cutoff=fmax(cutoff,current+.035);
                        while(replay.count&&CMTimeGetSeconds(CMSampleBufferGetPresentationTimeStamp((__bridge CMSampleBufferRef)replay.firstObject))<cutoff)
                            [replay removeObjectAtIndex:0];
                        heartbeat=hostSeconds();
                        if(!replay.count){
                            atomic_fetch_add(&self->recoveryFailures,1);
                            [self->submittedHistory removeAllObjects];[self->recoveryQueue removeAllObjects];
                            atomic_store(&self->latestEnd,current);
                            fprintf(stderr,"AUDIO_RECOVERY_EXHAUSTED cutoff=%.9f\n",cutoff);
                            actualRenderer.muted=originalMute;heartbeat=hostSeconds();
                            continue;
                        }
                        self->recoveryQueue=replay;
                        [self->submittedHistory removeAllObjects];
                        atomic_store(&self->latestEnd,current);
                        atomic_fetch_add(&self->recoveries,1);
                        actualRenderer.muted=originalMute;heartbeat=hostSeconds();
                        printf("AUDIO_RECOVERY_MUTE host=%.9f release=%.9f elapsedMs=%.3f original=%d\n",muteHost,heartbeat,(heartbeat-muteHost)*1000,originalMute);fflush(stdout);
                        double resume=CMTimeGetSeconds(CMSampleBufferGetPresentationTimeStamp((__bridge CMSampleBufferRef)replay.firstObject));
                        printf("AUDIO_RECOVERY host=%.9f gapMs=%.3f current=%.9f cutoff=%.9f resume=%.9f queued=%lu auto=%d oldEnd=%.9f\n",now,gap*1000,current,cutoff,resume,(unsigned long)replay.count,automatic,oldEnd);fflush(stdout);
                    }else{
                        atomic_fetch_add(&self->recoveryFailures,1);
                        printf("AUDIO_RECOVERY_UNAVAILABLE host=%.9f gapMs=%.3f current=%.9f lead=%.6f auto=%d\n",now,gap*1000,current,oldEnd-current,automatic);fflush(stdout);
                        actualRenderer.muted=originalMute;heartbeat=hostSeconds();
                        if(automatic){atomic_store(&self->failed,YES);break;}
                    }
                }
                double lead=atomic_load(&self->latestEnd)-current;
                if(self->sync.rate>0&&atomic_load(&self->enqueued)>0){
                    double previous=atomic_load(&self->minimumLead);
                    while(lead<previous&&!atomic_compare_exchange_weak(&self->minimumLead,&previous,lead)){}
                    if(lead<.075)atomic_fetch_add(&self->lowLead,1);
                }
                if(!self->renderer.isReadyForMoreMediaData||lead>self->maxAhead){
                    atomic_fetch_add(&self->blocked,1);usleep(2000);continue;
                }
                BOOL replaying=self->recoveryQueue.count>0;
                id item=replaying?self->recoveryQueue.firstObject:nil;
                if(replaying){
                    [self->recoveryQueue removeObjectAtIndex:0];
                    double replayPTS=CMTimeGetSeconds(CMSampleBufferGetPresentationTimeStamp((__bridge CMSampleBufferRef)item));
                    if(replayPTS<current){fprintf(stderr,"AUDIO_REPLAY_LATE source=%.9f current=%.9f\n",replayPTS,current);heartbeat=hostSeconds();continue;}
                }
                BOOL done=NO;
                if(!item){
                    [self->condition lock];
                    item=self->prefetch.firstObject;
                    if(item){[self->prefetch removeObjectAtIndex:0];[self->condition signal];}
                    done=!item&&atomic_load(&self->decoderEOF);
                    [self->condition unlock];
                }
                if(done){atomic_store(&self->eof,YES);break;}
                if(!item){if(self->sync.rate>0)atomic_fetch_add(&self->queueStarvation,1);usleep(2000);continue;}
                CMSampleBufferRef next=(__bridge CMSampleBufferRef)item;
                CMSampleBufferRef mapped=NULL;
                if(!replaying&&self->clockMap){
                    double srcPTS=CMTimeGetSeconds(CMSampleBufferGetPresentationTimeStamp(next));
                    double srcEnd=srcPTS+CMTimeGetSeconds(CMSampleBufferGetDuration(next));
                    mapped=[self->clockMap copyMappedAudio:next];
                    if(!mapped){fprintf(stderr,"AUDIO_RATE_MAP_ERROR source=%.9f\n",srcPTS);atomic_store(&self->failed,YES);break;}
                    atomic_store(&self->latestSourceEnd,srcEnd);
                    next=mapped;
                }
                CMSampleBufferRef adjusted=NULL;
                if(self->outputOffset!=0&&!replaying){
                    CMSampleTimingInfo timing;
                    CMItemCount entries=0;
                    if(CMSampleBufferGetSampleTimingInfoArray(next,1,&timing,&entries)!=noErr||entries!=1){if(mapped)CFRelease(mapped);atomic_store(&self->failed,YES);break;}
                    CMTime shift=CMTimeMakeWithSeconds(self->outputOffset,1000000000);
                    timing.presentationTimeStamp=CMTimeAdd(timing.presentationTimeStamp,shift);
                    if(CMTIME_IS_NUMERIC(timing.decodeTimeStamp))timing.decodeTimeStamp=CMTimeAdd(timing.decodeTimeStamp,shift);
                    if(CMSampleBufferCreateCopyWithNewTiming(kCFAllocatorDefault,next,1,&timing,&adjusted)!=noErr||!adjusted){if(mapped)CFRelease(mapped);atomic_store(&self->failed,YES);break;}
                    next=adjusted;
                }
                double pts=CMTimeGetSeconds(CMSampleBufferGetPresentationTimeStamp(next));
                CMTime duration=CMSampleBufferGetDuration(next);
                double end=pts+(CMTIME_IS_NUMERIC(duration)?CMTimeGetSeconds(duration):0);
                [self->renderer enqueueSampleBuffer:next];
                if(!self->video){
                    [self->submittedHistory addObject:(__bridge id)next];
                    // Retain only the recent past and all of the bounded
                    // prospective renderer queue. The feeder owns this list.
                    while(self->submittedHistory.count>0){
                        CMSampleBufferRef first=(__bridge CMSampleBufferRef)self->submittedHistory.firstObject;
                        double firstEnd=CMTimeGetSeconds(CMSampleBufferGetPresentationTimeStamp(first))+CMTimeGetSeconds(CMSampleBufferGetDuration(first));
                        if(firstEnd>=current-.15&&self->submittedHistory.count<=128)break;
                        [self->submittedHistory removeObjectAtIndex:0];
                    }
                    if(replaying)atomic_fetch_add(&self->replayBuffers,1);
                }
                if(adjusted)CFRelease(adjusted);if(mapped)CFRelease(mapped);
                atomic_fetch_add(&self->enqueued,1);atomic_store(&self->latestEnd,end);heartbeat=hostSeconds();
            }
        }
        if(self->flushObserver){[NSNotificationCenter.defaultCenter removeObserver:self->flushObserver];self->flushObserver=nil;}
    });
}
@end

