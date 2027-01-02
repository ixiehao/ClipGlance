import AppKit
import Metal
import QuartzCore

/// A fixed-profile G0 display surface. Host-clock targets are queued to Metal;
/// actual drawable feedback stays distinct from a source-frame commit.
@MainActor
public final class ScheduledMetalSurface: NSView {
    public struct Presentation {
        public let generation: UInt64
        public let sourceSeconds: Double
        public let target: Double?
        public let actual: Double
    }
    public var onPresentation: ((Presentation) -> Void)?
    public var compositorAdvance = 0.012
    public var audioTargetOffset = 0.002
    private var previousPresentation: Double?
    private var queue: MTLCommandQueue?
    private var pipeline: MTLRenderPipelineState?
    private var metalLayer: CAMetalLayer?
    public private(set) var submitted = 0
    public private(set) var observed = 0
    /// Hard presentation failures: missing window/layer/device/pipeline/queue,
    /// no drawable, texture/encoder allocation failure or Metal command-buffer
    /// error. A presented callback with presentedTime == 0 is tracked
    /// separately as an unconfirmed presentation because the system did not
    /// attach a display timestamp, not because encoding or compositing failed.
    public private(set) var failed = 0
    public private(set) var unconfirmed = 0
    /// Deterministic per-reason counters for every failed or unconfirmed
    /// presentation attempt.
    public private(set) var failureReasons: [String: Int] = [:]
    private func noteFailure(_ reason: String) {
        failed += 1
        failureReasons[reason, default: 0] += 1
    }
    private func noteUnconfirmed(_ reason: String) {
        unconfirmed += 1
        failureReasons[reason, default: 0] += 1
    }
    private var activeGeneration: UInt64?
    public private(set) var confirmedDisplayedGeneration: UInt64?
    private(set) var videoRotationQuarterTurns = 0
    private(set) var presentedRotationQuarterTurns: Int?
    private var pendingCommit: FrameCommit?
    private var retryTask: Task<Void,Never>?
    private var retryCount=0
    private var retryStartedAt=0.0
    /// Last non-zero presentedTime receipt (diagnostic only).
    public private(set) var lastPresentedTime: Double = 0
    public override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        configure()
    }
    public required init?(coder: NSCoder) {
        super.init(coder: coder)
        configure()
    }
    private func configure() {
        guard let device = MTLCreateSystemDefaultDevice(), let queue = device.makeCommandQueue() else { return }
        let metal = CAMetalLayer()
        metal.device = device
        metal.pixelFormat = .bgra8Unorm
        metal.framebufferOnly = true
        metal.presentsWithTransaction = false
        metal.displaySyncEnabled = true
        metal.maximumDrawableCount = 3
        metal.allowsNextDrawableTimeout = true
        wantsLayer = true
        layer = metal
        self.queue = queue
        metalLayer = metal
        pipeline = Self.makePipeline(device: device)
    }

    static func makePipeline(device: MTLDevice) -> MTLRenderPipelineState? {
        let shader = """
        #include <metal_stdlib>
        using namespace metal;
        struct V { float4 p [[position]]; float2 uv; };
        vertex V vert(uint i [[vertex_id]]) {
            float2 points[3]={float2(-1,-1),float2(3,-1),float2(-1,3)};
            V o; o.p=float4(points[i],0,1); o.uv=float2((points[i].x+1)/2,(1-points[i].y)/2); return o;
        }
        fragment float4 frag(V v [[stage_in]],texture2d<float> image [[texture(0)]],constant uint &turns [[buffer(0)]]) {
            constexpr sampler s(filter::linear);
            float2 uv=v.uv;
            // Image coordinates start at the top left; map each destination
            // pixel back into the unrotated source for clockwise rotation.
            if (turns==1) uv=float2(v.uv.y,1-v.uv.x);
            else if (turns==2) uv=1-v.uv;
            else if (turns==3) uv=float2(1-v.uv.y,v.uv.x);
            return float4(image.sample(s,uv).rgb,1);
        }
        """
        guard let library = try? device.makeLibrary(source: shader, options: nil) else { return nil }
        let desc = MTLRenderPipelineDescriptor()
        desc.vertexFunction = library.makeFunction(name:"vert")
        desc.fragmentFunction = library.makeFunction(name:"frag")
        desc.colorAttachments[0].pixelFormat = .bgra8Unorm
        return try? device.makeRenderPipelineState(descriptor: desc)
    }

    func setVideoRotation(_ turns: Int) {
        guard videoRotationQuarterTurns != turns else { return }
        videoRotationQuarterTurns = turns
        confirmedDisplayedGeneration = nil
        presentedRotationQuarterTurns = nil
    }

    /// The production drawable and an offscreen render target use the same
    /// texture upload, pipeline and coordinate transform.
    static func encodePixels(device: MTLDevice, pipeline: MTLRenderPipelineState, buffer: MTLCommandBuffer,
                             target: MTLTexture, width: Int, height: Int, pixels: Data, rotation: Int) -> String? {
        let td = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba8Unorm, width: width, height: height, mipmapped: false)
        td.storageMode = .shared
        td.usage = .shaderRead
        guard let texture = device.makeTexture(descriptor: td) else { return "no_texture" }
        pixels.withUnsafeBytes { bytes in
            if let address = bytes.baseAddress {
                texture.replace(region: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0, withBytes: address, bytesPerRow: width * 4)
            }
        }
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = target
        pass.colorAttachments[0].loadAction = .dontCare
        pass.colorAttachments[0].storeAction = .store
        guard let encoder = buffer.makeRenderCommandEncoder(descriptor: pass) else { return "no_encoder" }
        encoder.setRenderPipelineState(pipeline)
        encoder.setFragmentTexture(texture, index: 0)
        var turns = UInt32(rotation)
        encoder.setFragmentBytes(&turns, length: MemoryLayout<UInt32>.size, index: 0)
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        encoder.endEncoding()
        return nil
    }
    public override func layout() {
        super.layout()
        guard bounds.width > 0, bounds.height > 0 else { return }
        let scale = window?.backingScaleFactor ?? 1
        metalLayer?.drawableSize = CGSize(width: max(1,bounds.width*scale), height: max(1,bounds.height*scale))
        if let commit = pendingCommit, activeGeneration == commit.generation,
           confirmedDisplayedGeneration != commit.generation {
            scheduleConfirmedRetry(commit.generation)
        }
    }
    public override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        needsLayout = true
        layoutSubtreeIfNeeded()
        // A commit presented before the view had a window (or while the window
        // was offscreen) must keep trying for a real presented receipt.
        if window != nil, let commit = pendingCommit, activeGeneration == commit.generation,
           confirmedDisplayedGeneration != commit.generation {
            retryTask?.cancel(); retryTask = nil
            scheduleConfirmedRetry(commit.generation)
        }
    }
    public func resetTiming() {
        previousPresentation = nil
        activeGeneration = nil
        confirmedDisplayedGeneration=nil
        presentedRotationQuarterTurns=nil
        pendingCommit=nil
        retryTask?.cancel();retryTask=nil
        retryCount=0;retryStartedAt=0
    }
    @discardableResult
    public func present(_ commit: FrameCommit) -> Bool {
        resetTiming()
        pendingCommit=commit
        retryCount=0;retryStartedAt=ProcessInfo.processInfo.systemUptime
        activeGeneration=commit.generation
        let accepted=submit(source:commit.confirmedSourceTime,generation:commit.generation,
                            width:commit.width,height:commit.height,pixels:commit.pixelRGBA,target:nil)
        scheduleConfirmedRetry(commit.generation)
        return accepted
    }
    @discardableResult
    public func present(_ observation: PlaybackObservation) -> Bool {
        pendingCommit=nil;retryTask?.cancel();retryTask=nil
        confirmedDisplayedGeneration=nil
        return submit(source: observation.sourceTime, generation: observation.generation,
                      width: observation.width, height: observation.height, pixels: observation.pixels, target: observation.targetHostTime)
    }
    /// Re-presents an unconfirmed commit until the compositor returns a real
    /// `presentedTime > 0` receipt or the commit is superseded. Earlier builds
    /// stopped after ~0.64 s; under heavy system load or a briefly offscreen
    /// window every early receipt can be zero and a still-valid frame could
    /// then never be confirmed. Retrying longer does not relax confirmation:
    /// `presentedTime == 0` remains `unconfirmed`, never `confirmed`.
    private func scheduleConfirmedRetry(_ generation:UInt64){
        guard let commit=pendingCommit,commit.generation==generation,retryTask==nil,window != nil else{return}
        let delayMs: UInt64 = retryCount < 8 ? 80 : 160
        retryTask=Task { [weak self] in
            try? await Task.sleep(for:.milliseconds(delayMs))
            guard let self,!Task.isCancelled,self.activeGeneration==generation,self.pendingCommit?.generation==generation,self.window != nil else{return}
            self.retryTask=nil
            self.retryCount += 1
            let elapsed=ProcessInfo.processInfo.systemUptime-self.retryStartedAt
            guard elapsed < 30 else { return }
            _=self.submit(source:commit.confirmedSourceTime,generation:generation,width:commit.width,height:commit.height,pixels:commit.pixelRGBA,target:nil)
            self.scheduleConfirmedRetry(generation)
        }
    }
    private func submit(source: Double,generation: UInt64,width: Int,height: Int,pixels: Data,target:Double?) -> Bool {
        guard width>0,height>0,pixels.count==width*height*4 else { noteFailure("invalid_input");return false }
        guard window != nil else { noteFailure("no_window");return false }
        // A view can be mounted before SwiftUI offers its first layout. A
        // receipt for a placeholder 1×1 drawable is not a visible video frame.
        guard bounds.width > 0, bounds.height > 0 else { noteFailure("zero_bounds");return false }
        guard let metalLayer else { noteFailure("no_layer");return false }
        guard let device=metalLayer.device else { noteFailure("no_device");return false }
        guard let pipeline else { noteFailure("no_pipeline");return false }
        guard let queue else { noteFailure("no_queue");return false }
        guard let drawable=metalLayer.nextDrawable() else { noteFailure("no_drawable");return false }
        guard let buffer=queue.makeCommandBuffer() else { noteFailure("no_command_buffer");return false }
        let rotation = videoRotationQuarterTurns
        if let failure = Self.encodePixels(device: device, pipeline: pipeline, buffer: buffer, target: drawable.texture,
                                           width: width, height: height, pixels: pixels, rotation: rotation) {
            noteFailure(failure);return false
        }
        activeGeneration=generation
        drawable.addPresentedHandler { [weak self] drawable in
            let actual=drawable.presentedTime
            Task { @MainActor [weak self] in
                guard let self,self.activeGeneration==generation,self.videoRotationQuarterTurns==rotation else { return }
                guard actual>0 else { self.noteUnconfirmed("presented_time_zero");self.scheduleConfirmedRetry(generation);return }
                self.lastPresentedTime=actual
                self.observed += 1
                self.presentedRotationQuarterTurns=rotation
                if let pending=self.pendingCommit,pending.generation==generation,pending.confirmedSourceTime==source {
                    self.confirmedDisplayedGeneration=generation
                    self.pendingCommit=nil
                    self.retryTask?.cancel();self.retryTask=nil
                }
                self.previousPresentation=max(self.previousPresentation ?? 0,actual)
                self.onPresentation?(Presentation(generation:generation,sourceSeconds:source,target:target,actual:actual))
            }
        }
        buffer.addCompletedHandler { [weak self] completion in
            if completion.status == .error { Task { @MainActor [weak self] in self?.noteFailure("command_buffer_error") } }
        }
        if let target {
            var request=target-compositorAdvance
            if let previousPresentation,
               let fps=window?.screen?.maximumFramesPerSecond,fps>0 {
                let period=1/Double(fps)
                let nearest=previousPresentation+((target+audioTargetOffset-previousPresentation)/period).rounded()*period
                if nearest>previousPresentation { request=nearest-compositorAdvance }
            }
            buffer.present(drawable,atTime:request)
        } else { buffer.present(drawable) }
        submitted += 1
        buffer.commit()
        return true
    }
}
