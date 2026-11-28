import AVFoundation
import Speech
import SwiftUI
#if os(iOS)
import VisionKit
#endif

/// Records a voice note, then transcribes it on device when possible.
/// Calls `done` with the recording and its transcript (nil if transcription isn't available).
struct AudioRecorderSheet: View {
    let done: (URL, String?) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var recorder: AVAudioRecorder?
    @State private var fileURL = FileManager.default.temporaryDirectory.appending(path: "Recording-\(UUID().uuidString).m4a")
    @State private var elapsed: TimeInterval = 0
    @State private var state = Phase.ready
    @State private var message: String?

    enum Phase { case ready, recording, transcribing }

    var body: some View {
        VStack(spacing: 20) {
            Text(state == .transcribing ? "Transcribing…" : "Voice Note").font(.title2.bold())
            Text(Duration.seconds(elapsed).formatted(.time(pattern: .minuteSecond)))
                .font(.system(size: 44, weight: .light, design: .rounded).monospacedDigit())
            if let message {
                Text(message).font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.center)
            }
            switch state {
            case .ready:
                Button { Task { await start() } } label: {
                    Label("Record", systemImage: "record.circle").frame(minWidth: 160)
                }
                .buttonStyle(.borderedProminent).tint(.red).controlSize(.large)
            case .recording:
                Button { Task { await stop() } } label: {
                    Label("Stop and Add", systemImage: "stop.circle").frame(minWidth: 160)
                }
                .buttonStyle(.borderedProminent).controlSize(.large)
            case .transcribing:
                ProgressView()
            }
            Button("Cancel", role: .cancel) {
                recorder?.stop()
                try? FileManager.default.removeItem(at: fileURL)
                dismiss()
            }
            .disabled(state == .transcribing)
        }
        .padding(32)
        .frame(minWidth: 320)
        .task(id: state) {
            while state == .recording {
                elapsed = recorder?.currentTime ?? elapsed
                try? await Task.sleep(for: .milliseconds(250))
            }
        }
    }

    private func start() async {
        guard await AVAudioApplication.requestRecordPermission() else {
            message = "Page One needs microphone access to record. You can allow it in Settings."
            return
        }
        #if os(iOS)
        try? AVAudioSession.sharedInstance().setCategory(.playAndRecord, mode: .default, options: [.defaultToSpeaker])
        try? AVAudioSession.sharedInstance().setActive(true)
        #endif
        let settings: [String: Any] = [AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 44_100,
                                       AVNumberOfChannelsKey: 1, AVEncoderAudioQualityKey: AVAudioQuality.high.rawValue]
        do {
            let recorder = try AVAudioRecorder(url: fileURL, settings: settings)
            guard recorder.record() else { throw CocoaError(.fileWriteUnknown) }
            self.recorder = recorder
            state = .recording
        } catch {
            message = "Recording couldn't start: \(error.localizedDescription)"
        }
    }

    private func stop() async {
        recorder?.stop()
        recorder = nil
        #if os(iOS)
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        #endif
        state = .transcribing
        let transcript = await Transcriber.transcribe(fileURL)
        done(fileURL, transcript)
        dismiss()
    }
}

enum Transcriber {
    /// Transcribes an audio file, on device when the language supports it. Nil if not allowed or not possible.
    static func transcribe(_ url: URL) async -> String? {
        let status = await withCheckedContinuation { (continuation: CheckedContinuation<SFSpeechRecognizerAuthorizationStatus, Never>) in
            SFSpeechRecognizer.requestAuthorization { continuation.resume(returning: $0) }
        }
        guard status == .authorized, let recognizer = SFSpeechRecognizer(), recognizer.isAvailable else { return nil }
        let request = SFSpeechURLRecognitionRequest(url: url)
        request.requiresOnDeviceRecognition = recognizer.supportsOnDeviceRecognition
        request.addsPunctuation = true
        return await withCheckedContinuation { (continuation: CheckedContinuation<String?, Never>) in
            let once = ResumeOnce()
            recognizer.recognitionTask(with: request) { result, error in
                if let result, result.isFinal {
                    once.run { continuation.resume(returning: result.bestTranscription.formattedString) }
                } else if error != nil {
                    once.run { continuation.resume(returning: nil) }
                }
            }
        }
    }
}

/// Makes sure a continuation is resumed exactly once.
final class ResumeOnce: @unchecked Sendable {
    private var done = false
    private let lock = NSLock()

    func run(_ body: () -> Void) {
        lock.lock()
        defer { lock.unlock() }
        guard !done else { return }
        done = true
        body()
    }
}

#if os(iOS)
/// The system document camera; hands back the scanned pages as one PDF.
struct DocumentScannerView: UIViewControllerRepresentable {
    static var isSupported: Bool { VNDocumentCameraViewController.isSupported }

    let done: (Data) -> Void
    @Environment(\.dismiss) private var dismiss

    func makeUIViewController(context: Context) -> VNDocumentCameraViewController {
        let controller = VNDocumentCameraViewController()
        controller.delegate = context.coordinator
        return controller
    }

    func updateUIViewController(_ controller: VNDocumentCameraViewController, context: Context) {}

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    final class Coordinator: NSObject, VNDocumentCameraViewControllerDelegate {
        let parent: DocumentScannerView
        init(_ parent: DocumentScannerView) { self.parent = parent }

        func documentCameraViewController(_ controller: VNDocumentCameraViewController, didFinishWith scan: VNDocumentCameraScan) {
            let bounds = CGRect(x: 0, y: 0, width: 612, height: 792)
            let pdf = UIGraphicsPDFRenderer(bounds: bounds).pdfData { context in
                for page in 0..<scan.pageCount {
                    context.beginPage()
                    let image = scan.imageOfPage(at: page)
                    let scale = min(bounds.width / image.size.width, bounds.height / image.size.height)
                    let size = CGSize(width: image.size.width * scale, height: image.size.height * scale)
                    image.draw(in: CGRect(x: (bounds.width - size.width) / 2, y: (bounds.height - size.height) / 2,
                                          width: size.width, height: size.height))
                }
            }
            parent.done(pdf)
            parent.dismiss()
        }

        func documentCameraViewControllerDidCancel(_ controller: VNDocumentCameraViewController) { parent.dismiss() }

        func documentCameraViewController(_ controller: VNDocumentCameraViewController, didFailWithError error: Error) { parent.dismiss() }
    }
}
#endif

#if os(iOS)
/// The system camera in video mode; hands back the recorded movie file.
struct VideoCaptureView: UIViewControllerRepresentable {
    static var isSupported: Bool {
        UIImagePickerController.isSourceTypeAvailable(.camera)
            && (UIImagePickerController.availableMediaTypes(for: .camera) ?? []).contains("public.movie")
    }

    let done: (URL) -> Void
    @Environment(\.dismiss) private var dismiss

    func makeUIViewController(context: Context) -> UIImagePickerController {
        let picker = UIImagePickerController()
        picker.sourceType = .camera
        picker.mediaTypes = ["public.movie"]
        picker.cameraCaptureMode = .video
        picker.delegate = context.coordinator
        return picker
    }

    func updateUIViewController(_ controller: UIImagePickerController, context: Context) {}
    func makeCoordinator() -> Coordinator { Coordinator(self) }

    final class Coordinator: NSObject, UIImagePickerControllerDelegate, UINavigationControllerDelegate {
        let parent: VideoCaptureView
        init(_ parent: VideoCaptureView) { self.parent = parent }

        func imagePickerController(_ picker: UIImagePickerController, didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey: Any]) {
            if let url = info[.mediaURL] as? URL { parent.done(url) }
            parent.dismiss()
        }

        func imagePickerControllerDidCancel(_ picker: UIImagePickerController) { parent.dismiss() }
    }
}
#else
/// A small camera window for recording a video on the Mac.
struct VideoRecorderSheet: View {
    let done: (URL) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var recorder = VideoRecorder()

    var body: some View {
        VStack(spacing: 14) {
            CameraPreview(session: recorder.session)
                .frame(width: 480, height: 300)
                .clipShape(RoundedRectangle(cornerRadius: 10))
                .overlay {
                    if let problem = recorder.problem {
                        Text(problem).multilineTextAlignment(.center).padding().background(.regularMaterial)
                    }
                }
            HStack {
                Button("Cancel") { recorder.stop(); dismiss() }.keyboardShortcut(.cancelAction)
                Spacer()
                if recorder.isRecording {
                    Button("Stop and Add") {
                        Task {
                            if let url = await recorder.finish() { done(url) }
                            dismiss()
                        }
                    }
                    .buttonStyle(.borderedProminent).tint(.red)
                } else {
                    Button("Record") { recorder.start() }
                        .buttonStyle(.borderedProminent)
                        .disabled(recorder.problem != nil)
                }
            }
        }
        .padding(20)
        .task { await recorder.prepare() }
        .onDisappear { recorder.stop() }
    }
}

@MainActor @Observable
final class VideoRecorder: NSObject, AVCaptureFileOutputRecordingDelegate {
    let session = AVCaptureSession()
    private let output = AVCaptureMovieFileOutput()
    private var continuation: CheckedContinuation<URL?, Never>?
    var problem: String?
    var isRecording = false

    func prepare() async {
        guard await AVCaptureDevice.requestAccess(for: .video) else {
            problem = "Allow camera access for Page One in System Settings > Privacy & Security."
            return
        }
        _ = await AVCaptureDevice.requestAccess(for: .audio)
        guard let camera = AVCaptureDevice.default(for: .video), let input = try? AVCaptureDeviceInput(device: camera) else {
            problem = "No camera found."
            return
        }
        session.beginConfiguration()
        if session.canAddInput(input) { session.addInput(input) }
        if let mic = AVCaptureDevice.default(for: .audio), let micInput = try? AVCaptureDeviceInput(device: mic), session.canAddInput(micInput) {
            session.addInput(micInput)
        }
        if session.canAddOutput(output) { session.addOutput(output) }
        session.commitConfiguration()
        let session = session
        DispatchQueue.global().async { session.startRunning() }
    }

    func start() {
        let url = FileManager.default.temporaryDirectory.appending(path: "Video \(UUID().uuidString.prefix(8)).mov")
        output.startRecording(to: url, recordingDelegate: self)
        isRecording = true
    }

    func finish() async -> URL? {
        await withCheckedContinuation { continuation in
            self.continuation = continuation
            output.stopRecording()
        }
    }

    func stop() {
        if output.isRecording { output.stopRecording() }
        let session = session
        DispatchQueue.global().async { if session.isRunning { session.stopRunning() } }
        isRecording = false
    }

    nonisolated func fileOutput(_ output: AVCaptureFileOutput, didFinishRecordingTo url: URL, from connections: [AVCaptureConnection], error: Error?) {
        Task { @MainActor in
            isRecording = false
            continuation?.resume(returning: url)
            continuation = nil
        }
    }
}

struct CameraPreview: NSViewRepresentable {
    let session: AVCaptureSession

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        view.wantsLayer = true
        let layer = AVCaptureVideoPreviewLayer(session: session)
        layer.videoGravity = .resizeAspectFill
        view.layer = layer
        return view
    }

    func updateNSView(_ view: NSView, context: Context) {}
}
#endif
