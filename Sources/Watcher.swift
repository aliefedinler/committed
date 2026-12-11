// Camera + Vision: grabs ~4 frames a second from the built-in camera and turns
// each into a `Frame`. Nothing is stored or sent anywhere; pixels are dropped as
// soon as Vision is done with them.
import AVFoundation
import Vision

final class Watcher: NSObject, AVCaptureVideoDataOutputSampleBufferDelegate {
    var onFrame: ((Frame) -> Void)?
    var onError: ((String) -> Void)?

    private let session = AVCaptureSession()
    private let queue = DispatchQueue(label: "committed.camera")
    private var lastProcessed = 0.0
    private var frameCount = 0
    private let interval = 0.25
    private var configured = false

    var isRunning: Bool { session.isRunning }

    func start() {
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized: queue.async { self.configureAndRun() }
        case .notDetermined:
            AVCaptureDevice.requestAccess(for: .video) { ok in
                if ok { self.queue.async { self.configureAndRun() } }
                else { self.onError?("Camera access denied. Allow Committed in System Settings → Privacy & Security → Camera.") }
            }
        default:
            onError?("Camera access denied. Allow Committed in System Settings → Privacy & Security → Camera.")
        }
    }

    func stop() { queue.async { if self.session.isRunning { self.session.stopRunning() } } }

    private func configureAndRun() {
        if !configured {
            session.beginConfiguration()
            session.sessionPreset = .vga640x480
            let device = AVCaptureDevice.DiscoverySession(deviceTypes: [.builtInWideAngleCamera],
                                                          mediaType: .video, position: .unspecified).devices.first
                ?? AVCaptureDevice.default(for: .video)
            guard let device, let input = try? AVCaptureDeviceInput(device: device), session.canAddInput(input) else {
                session.commitConfiguration()
                onError?("No camera available.")
                return
            }
            session.addInput(input)
            let output = AVCaptureVideoDataOutput()
            output.alwaysDiscardsLateVideoFrames = true
            output.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA]
            output.setSampleBufferDelegate(self, queue: queue)
            if session.canAddOutput(output) { session.addOutput(output) }
            session.commitConfiguration()
            configured = true
        }
        session.startRunning()
    }

    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        let now = Date().timeIntervalSince1970
        guard now - lastProcessed >= interval, let pixels = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        lastProcessed = now
        frameCount += 1
        onFrame?(Watcher.analyze(pixels, at: now, classify: frameCount % 2 == 0))
    }

    /// Run the Vision requests on one image. `classify` runs the (slower) whole-image
    /// classifier that knows the "phone" label; we do that every other frame.
    static func analyze(_ pixels: CVPixelBuffer, at t: Double, classify: Bool) -> Frame {
        let faces = VNDetectFaceRectanglesRequest()
        faces.revision = VNDetectFaceRectanglesRequestRevision3   // gives yaw + pitch
        let hands = VNDetectHumanHandPoseRequest()
        hands.maximumHandCount = 2
        let body = VNDetectHumanBodyPoseRequest()
        let classifier = VNClassifyImageRequest()
        var requests: [VNRequest] = [faces, hands, body]
        if classify { requests.append(classifier) }

        let handler = VNImageRequestHandler(cvPixelBuffer: pixels, orientation: .upMirrored)
        try? handler.perform(requests)
        return frame(at: t, faces: faces.results, hands: hands.results, bodies: body.results,
                     classes: classify ? classifier.results : nil)
    }

    static func frame(at t: Double, faces: [VNFaceObservation]?, hands: [VNHumanHandPoseObservation]?,
                      bodies: [VNHumanBodyPoseObservation]?, classes: [VNClassificationObservation]?) -> Frame {
        var f = Frame(t: t)
        // Biggest face = you (ignores people walking by in the background).
        if let face = faces?.max(by: { $0.boundingBox.height < $1.boundingBox.height }), face.confidence > 0.5 {
            f.face = true
            f.yaw = face.yaw.map { $0.doubleValue * 180 / .pi }
            f.pitch = face.pitch.map { $0.doubleValue * 180 / .pi }
            f.faceCenterY = face.boundingBox.midY
            f.faceHeight = face.boundingBox.height
        }
        // Centre height of each real, mostly-visible hand.
        let handYs: [Double] = (hands ?? []).compactMap { h in
            guard let pts = try? h.recognizedPoints(.all) else { return nil }
            let good = pts.values.filter { $0.confidence > 0.4 }
            guard good.count >= 10 else { return nil }
            return good.map { Double($0.location.y) }.reduce(0, +) / Double(good.count)
        }
        f.handTopY = handYs.max()
        // Only hands below your face count as maybe-holding-a-phone.
        if let y = f.faceCenterY, let h = f.faceHeight {
            f.hands = handYs.filter { $0 < y - h / 2 }.count
        } else {
            f.hands = handYs.count
        }

        if let b = bodies?.first, let pts = try? b.recognizedPoints(.all) {
            func p(_ j: VNHumanBodyPoseObservation.JointName) -> CGPoint? {
                pts[j].flatMap { $0.confidence > 0.3 ? $0.location : nil }
            }
            if p(.nose) != nil || p(.neck) != nil { f.body = true }
            if let n = p(.nose), let l = p(.leftShoulder), let r = p(.rightShoulder) {
                let width = abs(l.x - r.x)
                if width > 0.05 { f.neckRatio = Double((n.y - (l.y + r.y) / 2) / width) }
            }
        }
        if let classes {
            f.phoneConfidence = Double(classes.first { $0.identifier == "phone" }?.confidence ?? 0)
        }
        return f
    }
}
