import AppKit
import Foundation
import NextFramePlayerCompatibilityCore

/// Owns one verified, private read-only trusted-runtime snapshot for the
/// lifetime of a G0 window. Every dylib, executable and worker process used by
/// the session is resolved beneath this snapshot; no runtime path comes from
/// the environment.
public final class CompatibilityRuntime {
    public let configuration: BackendConfiguration
    /// Always resolved beneath this session's verified read-only snapshot
    /// (`runtime/bin/ffprobe`). There is no environment or Homebrew fallback.
    public let ffprobe: URL
    public let trustedRoot: URL
    public let snapshotPath: String?
    public private(set) var trustedError: String?
    private let handle: OpaquePointer?
    public var trustedAvailable: Bool { handle != nil }
    /// C handle of the verified runtime snapshot (read-only use).
    public var trustedHandle: OpaquePointer? { handle }
    public init(configuration: BackendConfiguration, trustedRoot: URL) {
        self.configuration=configuration
        self.trustedRoot=trustedRoot
        var buffer=[CChar](repeating:0,count:512)
        let opened=nfp_trusted_open(trustedRoot.path,&buffer,buffer.count)
        self.handle=opened
        if let opened, let snapshot=nfp_trusted_snapshot(opened) {
            self.snapshotPath=String(cString:snapshot)
        } else { self.snapshotPath=nil }
        if let opened, let probe=nfp_trusted_path(opened,"runtime/bin/ffprobe") {
            self.ffprobe=URL(fileURLWithPath:String(cString:probe))
        } else {
            self.ffprobe=URL(fileURLWithPath:"/invalid/nfp-g0-ffprobe-unavailable")
        }
        if opened == nil { self.trustedError=String(cString:buffer) }
    }
    deinit { if let handle { nfp_trusted_close(handle) } }
    public static func configured() throws -> CompatibilityRuntime {
        let env=ProcessInfo.processInfo.environment
        guard let resources = Bundle.main.resourceURL else {
            throw TrustedRuntimeError(code: "TRUSTED_ROOT_NOT_CONFIGURED")
        }
        let root = resources.appendingPathComponent("G0Runtime", isDirectory: true)
        guard FileManager.default.isExecutableFile(atPath: root.appendingPathComponent("bin/trusted-launcher").path) else {
            throw TrustedRuntimeError(code: "COMPATIBILITY_RUNTIME_NOT_INSTALLED")
        }
        var config=BackendConfiguration(library:root.appendingPathComponent("runtime/lib/libmpv.2.dylib"))
        config.audioOutput=env["NFP_G0_GUI_AUDIO"] ?? "coreaudio"
        config.audioDevice=env["NFP_G0_GUI_AUDIO_DEVICE"]
        // Explicit per-output calibration only. No global device mutation.
        config.audioDelay=Double(env["NFP_G0_GUI_AUDIO_DELAY"] ?? "0") ?? 0
        let runtime=CompatibilityRuntime(configuration:config,trustedRoot:root)
        guard runtime.trustedAvailable else { throw TrustedRuntimeError(code:runtime.trustedError ?? "TRUSTED_RUNTIME_REJECTED") }
        return runtime
    }
}

private struct FileIdentity: Equatable {
    let size: UInt64, inode: UInt64, device: UInt64, modified: Date
    init(_ url:URL) throws {
        let a=try FileManager.default.attributesOfItem(atPath:url.path)
        guard let size=(a[.size] as? NSNumber)?.uint64Value,
              let inode=(a[.systemFileNumber] as? NSNumber)?.uint64Value,
              let device=(a[.systemNumber] as? NSNumber)?.uint64Value,
              let modified=a[.modificationDate] as? Date,
              a[.type] as? FileAttributeType == .typeRegular else { throw BackendError.invalidInput }
        self.size=size;self.inode=inode;self.device=device;self.modified=modified
    }
}

/// A G0-only AppKit panel shared by all three actual host GUI entry points.
/// Native playback remains the default; the host supplies the opened original
/// file and receives a confirmed relative source position on explicit Apply.
@MainActor
public final class CompatibilityPanel: NSView {
    public let source:URL
    public let language: PlayerLanguage
    private func text(_ key: String) -> String { PlayerText.string(key, language: language) }
    public let surface=ScheduledMetalSurface(frame:.zero)
    public let unifiedButton=NSButton(checkboxWithTitle:"系统统一时基 (G0)",target:nil,action:nil)
    private let unifiedSurface=NSView(frame:.zero)
    private var unified:OpaquePointer?
    public private(set) var unifiedPresented:UInt64=0
    public private(set) var unifiedHardwareFrames:UInt64=0
    public private(set) var unifiedDroppedFrames:UInt64=0
    public private(set) var unifiedSourceTime:Double?
    public var isUnifiedPlaybackActive:Bool{unified != nil}
    public var g0TestGeneration:Int { guard let unified else{return 0}; return Int(nfp_unified_generation(unified)) }
    /// Read-only worker process identities for telemetry and external fault
    /// tests. Faults are induced by the test harness with kill(2); the runtime
    /// exposes no fault-injection hook.
    public func g0WorkerProcessIDs()->(audio:Int32,video:Int32) {
        guard let unified else{return (-1,-1)}
        var audio:Int32 = -1, video:Int32 = -1
        _ = nfp_unified_worker_pids(unified,&audio,&video)
        return (audio,video)
    }
    public let playButton=NSButton(title:"播放",target:nil,action:nil)
    public let previousButton=NSButton(title:"上一帧",target:nil,action:nil)
    public let nextButton=NSButton(title:"下一帧",target:nil,action:nil)
    public let applyButton=NSButton(title:"使用当前帧",target:nil,action:nil)
    public let seekSlider=NSSlider(value:0,minValue:0,maxValue:1,target:nil,action:nil)
    public let statusLabel=NSTextField(labelWithString:"正在读取源时间轴…")
    public let audioTrackField=NSTextField(string:"1")
    public let audioTrackButton=NSButton(title:"选择音轨",target:nil,action:nil)
    public private(set) var lastCommit:FrameCommit?
    public private(set) var ready=false
    public private(set) var isBusy=false
    /// Stage telemetry for readiness-timeout analysis. These fields are
    /// observational only and never change verification decisions.
    public private(set) var loadStage="idle"
    public private(set) var loadError:String?
    public private(set) var stageLog:[String]=[]
    private var loadStartUptime=0.0
    private func uptime() -> Double { ProcessInfo.processInfo.systemUptime }
    private func trace(_ stage:String, _ detail:String="") {
        let now=uptime()
        let ms = loadStartUptime>0 ? (now-loadStartUptime)*1000 : 0
        loadStage=stage
        if stage.hasPrefix("load_failed")||stage.hasPrefix("perform_failed"){loadError=detail}
        let line=String(format:"G0_PANEL_STAGE t=%.3f ms=%.1f stage=%@%@",now,ms,stage,detail.isEmpty ? "":" detail="+detail)
        stageLog.append(line)
        if stageLog.count>64 { stageLog.removeFirst(stageLog.count-64) }
        FileHandle.standardError.write(Data((line+"\n").utf8))
    }
    public var probeIdentity:String { "ffprobe=\(runtime.ffprobe.path) snapshot=\(runtime.snapshotPath ?? "none")" }
    /// Read-only diagnostic snapshot (never alters state or confirmation).
    public var unifiedDiagnostics:String {
        guard let unified else{return "unified=none"}
        var buffer=[CChar](repeating:0,count:1536)
        _=nfp_unified_diagnostics(unified,&buffer,buffer.count)
        return String(cString:buffer)
    }
    public func g0Snapshot() -> String {
        let confirmed=surface.confirmedDisplayedGeneration.map{String($0)} ?? "nil"
        let win=window
        let occlusion=win.map{ $0.occlusionState.contains(.visible) ? "visible":"occluded" } ?? "no-window"
        let onscreen=(win?.screen != nil) ? "on":"off"
        let reasons=surface.failureReasons.sorted{$0.key<$1.key}.map{"\($0.key):\($0.value)"}.joined(separator:",")
        let unifiedState=unified != nil ? "1":"0"
        return "stage=\(loadStage) ready=\(ready) busy=\(isBusy) error=\(loadError ?? "none") status=\(statusLabel.stringValue) applyEnabled=\(applyButton.isEnabled) gen=\(lastCommit?.generation ?? 0) frame=\(lastCommit?.frameIndex ?? -1) confirmedGen=\(confirmed) submitted=\(surface.submitted) observed=\(surface.observed) failed=\(surface.failed) unconfirmed=\(surface.unconfirmed) reasons=\(reasons.isEmpty ? "none":reasons) window=\(occlusion) screen=\(onscreen) unifiedActive=\(unifiedState) unifiedPresented=\(unifiedPresented) unifiedGen=\(g0TestGeneration) unifiedSource=\(unifiedSourceTime ?? -1) [\(unifiedDiagnostics)]"
    }
    private let runtime:CompatibilityRuntime
    private let startingPosition:Double
    private let onConfirmed:(HostFrameSelection)->Void
    private var timeline:FrameTimeline?
    private var identity:FileIdentity?
    private var session:OptionalMPVSession?
    private var operation:Task<Void,Never>?
    private var playback:Task<Void,Never>?
    private var closed=false
    private var activity:UInt64=0
    public init(source:URL, start:Double, runtime:CompatibilityRuntime, language: PlayerLanguage = .system, onConfirmed:@escaping(HostFrameSelection)->Void) {
        self.source=source; self.language=language; startingPosition=start;self.runtime=runtime;self.onConfirmed=onConfirmed
        super.init(frame:NSRect(x:0,y:0,width:760,height:480))
        unifiedButton.title = text("System A/V Clock")
        previousButton.title = text("Previous Frame")
        playButton.title = text("Play")
        nextButton.title = text("Next Frame")
        applyButton.title = text("Use Current Frame")
        audioTrackButton.title = text("Select Audio Track")
        statusLabel.stringValue = text("Reading media timeline…")
        construct()
    }
    public required init?(coder:NSCoder){return nil}
    private func construct(){
        let title=NSTextField(labelWithString:text("Compatibility Playback") + " · " + source.lastPathComponent)
        title.font = .boldSystemFont(ofSize:15)
        title.lineBreakMode = .byTruncatingMiddle
        let controls=NSStackView(views:[previousButton,playButton,nextButton,audioTrackField,audioTrackButton,applyButton])
        controls.orientation = .horizontal;controls.spacing=10
        audioTrackField.widthAnchor.constraint(equalToConstant:44).isActive=true
        let preview=NSView(frame:.zero)
        for view in [surface,unifiedSurface]{
            view.translatesAutoresizingMaskIntoConstraints=false
            preview.addSubview(view)
            NSLayoutConstraint.activate([view.leadingAnchor.constraint(equalTo:preview.leadingAnchor),view.trailingAnchor.constraint(equalTo:preview.trailingAnchor),
                                         view.topAnchor.constraint(equalTo:preview.topAnchor),view.bottomAnchor.constraint(equalTo:preview.bottomAnchor)])
        }
        unifiedSurface.isHidden=true
        unifiedButton.setAccessibilityIdentifier("g0-unified-clock")
        unifiedButton.isHidden = !runtime.trustedAvailable
        unifiedButton.state = .off
        let stack=NSStackView(views:[title,preview,seekSlider,controls,unifiedButton,statusLabel])
        stack.orientation = .vertical;stack.alignment = .leading;stack.spacing=10
        stack.translatesAutoresizingMaskIntoConstraints=false
        addSubview(stack);NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo:leadingAnchor,constant:16),stack.trailingAnchor.constraint(equalTo:trailingAnchor,constant:-16),
            stack.topAnchor.constraint(equalTo:topAnchor,constant:14),stack.bottomAnchor.constraint(equalTo:bottomAnchor,constant:-14),
            preview.widthAnchor.constraint(equalTo:stack.widthAnchor),preview.heightAnchor.constraint(greaterThanOrEqualToConstant:245),
            seekSlider.widthAnchor.constraint(equalTo:stack.widthAnchor)
        ])
        surface.setAccessibilityIdentifier("g0-metal-surface")
        surface.onPresentation={ [weak self] _ in self?.updateControls() }
        let actions:[(NSButton,Selector,String)]=[(playButton,#selector(togglePlay),"g0-play"),(previousButton,#selector(previous),"g0-previous"),(nextButton,#selector(next),"g0-next"),(applyButton,#selector(apply),"g0-apply"),(audioTrackButton,#selector(selectTrack),"g0-track")]
        for (button,selector,id) in actions {button.target=self;button.action=selector;button.setAccessibilityIdentifier(id)}
        seekSlider.target=self;seekSlider.action=#selector(seek);seekSlider.isContinuous=false;seekSlider.setAccessibilityIdentifier("g0-seek")
        updateControls()
    }
    public func load(){
        guard !closed,!ready,!isBusy else{return}
        loadStartUptime=uptime()
        guard runtime.trustedAvailable else{statusLabel.stringValue=String(format: text("Compatibility runtime verification failed: %@"), runtime.trustedError ?? "rejected");trace("load_rejected",runtime.trustedError ?? "rejected");return}
        isBusy=true;updateControls();let token=activity
        trace("load_begin","ffprobe=\(runtime.ffprobe.path) snapshot=\(runtime.snapshotPath ?? "none")")
        operation=Task { [weak self] in
            guard let self else{return}
            do{
                trace("file_identity_begin")
                let identity=try FileIdentity(source)
                trace("file_identity_done")
                trace("probe_begin")
                let timeline=try await SourceTimelineProbe.read(source,ffprobe:runtime.ffprobe)
                trace("probe_done","frames=\(timeline.starts.count) end=\(timeline.end)")
                guard !Task.isCancelled,!closed,activity==token,try FileIdentity(source)==identity else{throw BackendError.superseded}
                self.identity=identity; self.timeline=timeline
                trace("session_create")
                let session=OptionalMPVSession(configuration:runtime.configuration,trustedRuntime:runtime.trustedHandle,width:640,height:360);self.session=session
                trace("session_open_begin")
                var commit=try await session.open(source,timeline:timeline)
                trace("session_open_done","engineTime=\(commit.engineTime)")
                let offset=startingPosition.isFinite ? max(0,startingPosition):0
                let target=min(timeline.end.nextDown,timeline.starts[0]+offset)
                if let index=timeline.frame(at:target),index != 0 {trace("initial_seek_begin");commit=try await session.seek(to:target);trace("initial_seek_done","frame=\(commit.frameIndex)")}
                guard !Task.isCancelled,!closed,activity==token else{session.close();trace("load_superseded");return}
                seekSlider.maxValue=timeline.end-timeline.starts[0]
                ready=true;trace("ready","frame=\(commit.frameIndex) time=\(commit.confirmedSourceTime)")
                accept(commit)
            }catch{if !closed,activity==token{let message=String(format: text("Compatibility backend could not start: %@"), String(describing: error));statusLabel.stringValue=message;trace("load_failed","\(error)");FileHandle.standardError.write(Data(("G0_PANEL_LOAD_ERROR "+message+"\n").utf8))}}
            if !closed,activity==token{isBusy=false;trace("load_busy_end");updateControls();trace("load_controls_updated","ready=\(ready) apply=\(applyButton.isEnabled) confirmedGen=\(surface.confirmedDisplayedGeneration.map{String($0)} ?? "nil") lastGen=\(lastCommit?.generation ?? 0)")}
        }
    }
    private func updateControls(){
        let playing=session?.isPlaying==true || unified != nil
        playButton.title=playing ? text("Pause") : text("Play")
        playButton.isEnabled=ready && !isBusy
        unifiedButton.isEnabled=ready && !isBusy && !playing && runtime.trustedAvailable
        seekSlider.isEnabled=ready && !isBusy && (!playing || unified != nil)
        previousButton.isEnabled=ready && !isBusy && !playing && (lastCommit?.frameIndex ?? 0)>0
        nextButton.isEnabled=ready && !isBusy && !playing && (lastCommit?.frameIndex ?? 0)+1 < (timeline?.starts.count ?? 0)
        audioTrackButton.isEnabled=ready && !isBusy && !playing
        applyButton.isEnabled=ready && !isBusy && session?.captureConfirmedFrame() != nil && !playing && lastCommit?.generation==surface.confirmedDisplayedGeneration
    }
    private func accept(_ commit:FrameCommit){
        guard !closed,let timeline else{return}
        lastCommit=commit
        seekSlider.doubleValue=commit.confirmedSourceTime-timeline.starts[0]
        let accepted=surface.present(commit)
        statusLabel.stringValue=String(format:text("Source frame %d · %.3f s · %@"),commit.frameIndex,seekSlider.doubleValue,session?.hardwareDecoder ?? text("Software"))
        trace("accepted","frame=\(commit.frameIndex) gen=\(commit.generation) accepted=\(accepted) confirmedGen=\(surface.confirmedDisplayedGeneration.map{String($0)} ?? "nil")")
    }
    private func perform(_ transform:@escaping(OptionalMPVSession)async throws->FrameCommit, name:String="operation"){
        guard !closed,!isBusy,let session else{return}
        playback?.cancel();playback=nil
        isBusy=true;updateControls();activity &+= 1;let token=activity
        trace("perform_begin",name)
        operation=Task { [weak self] in
            guard let self else{return}
            do{
                let commit=try await transform(session)
                guard !Task.isCancelled,!closed,activity==token else{return}
                trace("perform_done",name);accept(commit)
            }catch{if !closed,activity==token{statusLabel.stringValue=String(format: text("Seek failed: %@"), String(describing: error));trace("perform_failed","\(name):\(error)")}}
            if !closed,activity==token{isBusy=false;updateControls();trace("perform_busy_end",name)}
        }
    }
    @objc private func previous(){perform{try await $0.step(-1)}}
    @objc private func next(){perform{try await $0.step(1)}}
    @objc private func seek(){
        guard let timeline else{return}
        let time=min(timeline.end.nextDown,timeline.starts[0]+seekSlider.doubleValue)
        if let unified {
            guard let index=timeline.frame(at:time),nfp_unified_seek(unified,timeline.starts[index])==0 else {
                statusLabel.stringValue=text("System clock seek failed");return
            }
            statusLabel.stringValue=text("Seeking…")
            return
        }
        perform({try await $0.seek(to:time)},name:"seek")
    }
    @objc private func selectTrack(){
        let track=audioTrackField.stringValue.trimmingCharacters(in:.whitespacesAndNewlines)
        perform({try await $0.selectAudioTrack(track)},name:"selectTrack")
    }
    @objc private func togglePlay(){
        guard let session,!closed,!isBusy else{return}
        if unified != nil {stopUnifiedAndConfirm();return}
        if session.isPlaying{perform({try await $0.pauseAndConfirm()},name:"pause");return}
        if unifiedButton.state == .on {startUnified();return}
        do{try session.startPlayback();updateControls()}catch{statusLabel.stringValue=String(format: text("Playback failed: %@"), String(describing: error));return}
        playback=Task { [weak self] in
            guard let self else{return}
            while !Task.isCancelled,!closed,session.isPlaying {
                do{
                    if let frame=try session.pumpPlaybackFrame(scheduled:true){
                        _=surface.present(frame)
                        if let timeline { seekSlider.doubleValue=frame.sourceTime-timeline.starts[0] }
                    }
                }catch{
                    try? session.pause()
                    statusLabel.stringValue=String(format: text("Playback failed: %@"), String(describing: error))
                    updateControls();return
                }
                try? await Task.sleep(for:.milliseconds(2))
            }
            if !closed,!Task.isCancelled{perform({try await $0.pauseAndConfirm()},name:"pauseAfterPlayback")}
        }
    }
    private func startUnified(){
        guard let session,let commit=session.captureConfirmedFrame(),let trusted=runtime.trustedHandle,
              let identity,(try? FileIdentity(source))==identity else{
            statusLabel.stringValue=text("System clock unavailable. Reopen the source.");return
        }
        trace("unified_begin")
        do {
            let ordinal=try session.sourceAudioTrackOrdinal()
            surface.resetTiming();surface.isHidden=true;unifiedSurface.isHidden=false
            unifiedSurface.layoutSubtreeIfNeeded()
            let configured=runtime.configuration.audioDevice
            let uid=ProcessInfo.processInfo.environment["NFP_G0_UNIFIED_AUDIO_UID"] ?? configured.map{$0.hasPrefix("coreaudio/") ? String($0.dropFirst("coreaudio/".count)):$0}
            let mute=runtime.configuration.audioOutput=="null"
            let env=ProcessInfo.processInfo.environment
            let audioOffset=(Double(env["NFP_G0_UNIFIED_AUDIO_OFFSET_MS"] ?? "") ?? 0)/1000
            let videoOffset=(Double(env["NFP_G0_UNIFIED_VIDEO_OFFSET_MS"] ?? "") ?? 0)/1000
            guard let handle=nfp_unified_create_trusted(trusted,Unmanaged.passUnretained(unifiedSurface).toOpaque(),source.path,
                                                commit.confirmedSourceTime,Int32(ordinal),uid,audioOffset,videoOffset,mute ? 1:0,0) else{
                throw BackendError.unavailable
            }
            unified=handle;unifiedPresented=0;unifiedHardwareFrames=0;unifiedDroppedFrames=0;unifiedSourceTime=commit.confirmedSourceTime
            trace("unified_created","start=\(commit.confirmedSourceTime)")
            statusLabel.stringValue=text("System audio clock · Buffering…")
            updateControls()
            playback=Task{ [weak self] in
                guard let self else{return}
                while !Task.isCancelled,!closed,self.unified==handle {
                    var position=0.0,presented:UInt64=0,hardware:UInt64=0,dropped:UInt64=0
                    let state=nfp_unified_poll(handle,&position,&presented,&hardware,&dropped)
                    unifiedPresented=presented;unifiedHardwareFrames=hardware;unifiedDroppedFrames=dropped
                    if position.isFinite{unifiedSourceTime=position;if let timeline{seekSlider.doubleValue=max(0,position-timeline.starts[0])}}
                    if state==2{statusLabel.stringValue=String(format:text("System clock %.3f s · Hardware %llu · Presented %llu"),seekSlider.doubleValue,hardware,presented)}
                    if state<0||state==3{
                        trace("unified_poll_exit","state=\(state) presented=\(presented) diag=\(unifiedDiagnostics)")
                        if state<0{unifiedButton.state = .off;statusLabel.stringValue=text("System clock stopped. You can continue with libmpv.")}
                        stopUnifiedAndConfirm();return
                    }
                    try? await Task.sleep(for:.milliseconds(20))
                }
            }
        }catch{
            unifiedSurface.isHidden=true;surface.isHidden=false
            trace("unified_failed","\(error)")
            accept(commit)
            statusLabel.stringValue=String(format: text("System clock unavailable: %@"), String(describing: error))
            unifiedButton.state = .off
            updateControls()
        }
    }
    private func stopUnifiedAndConfirm(){
        guard let handle=unified,let timeline else{return}
        playback?.cancel();playback=nil
        unified=nil
        trace("unified_stop","presented=\(unifiedPresented) gen=\(g0TestGeneration) diag=\(unifiedDiagnostics)")
        let captured=nfp_unified_destroy(handle)
        unifiedSurface.isHidden=true;surface.isHidden=false
        let position=captured.isFinite ? captured:(unifiedSourceTime ?? timeline.starts[0])
        let target=min(timeline.end.nextDown,max(timeline.starts[0],position))
        perform({try await $0.seek(to:target)},name:"stopUnifiedSeek")
    }
    @objc private func apply(){
        guard !closed,!isBusy,unified==nil,let timeline,let identity,let commit=session?.captureConfirmedFrame(),surface.confirmedDisplayedGeneration==commit.generation,
              (try? FileIdentity(source))==identity else{
            statusLabel.stringValue=text("Source changed or frame has not been confirmed.");return
        }
        onConfirmed(HostFrameSelection(source:source,frameIndex:commit.frameIndex,sourceSeconds:commit.confirmedSourceTime,
                                       relativeSeconds:commit.confirmedSourceTime-timeline.starts[0],width:commit.width,height:commit.height,duration:timeline.end-timeline.starts[0],pixels:commit.pixelRGBA))
    }
    public func close(){
        guard !closed else{return}
        closed=true;activity &+= 1
        playback?.cancel();operation?.cancel()
        playback=nil;operation=nil
        if let handle=unified{unified=nil;_ = nfp_unified_destroy(handle)}
        session?.close();session=nil
        ready=false;lastCommit=nil;surface.resetTiming();updateControls()
    }
}

@MainActor
public final class CompatibilityWindow:NSWindowController,NSWindowDelegate {
    private static var retained:[UUID:CompatibilityWindow]=[:]
    private let token=UUID()
    public let panel:CompatibilityPanel
    private init(panel:CompatibilityPanel){
        self.panel=panel
        let window=NSWindow(contentRect:NSRect(x:0,y:0,width:760,height:480),
                            styleMask:[.titled,.closable,.resizable],backing:.buffered,defer:false)
        window.title=PlayerText.string("Compatibility Playback", language: panel.language);window.contentView=panel;window.center()
        super.init(window:window);window.delegate=self
    }
    public required init?(coder:NSCoder){return nil}
    @discardableResult public static func open(source:URL,start:Double,runtime:CompatibilityRuntime?=nil,language: PlayerLanguage = .system,
                                               onConfirmed:@escaping(HostFrameSelection)->Void)throws->CompatibilityWindow{
        let runtime=try runtime ?? .configured()
        guard runtime.trustedAvailable else { throw TrustedRuntimeError(code:runtime.trustedError ?? "TRUSTED_RUNTIME_REJECTED") }
        let panel=CompatibilityPanel(source:source,start:start,runtime:runtime,language:language,onConfirmed:onConfirmed)
        let controller=CompatibilityWindow(panel:panel)
        retained[controller.token]=controller
        controller.showWindow(nil); controller.window?.makeKeyAndOrderFront(nil); panel.load()
        return controller
    }
    public func windowWillClose(_ notification:Notification){
        panel.close();Self.retained[token]=nil
    }
    public static func showError(_ error:Error, language: PlayerLanguage = .system){
        let alert=NSAlert();alert.messageText=PlayerText.string("Compatibility playback unavailable", language: language);alert.informativeText=String(describing:error);alert.runModal()
    }
}
