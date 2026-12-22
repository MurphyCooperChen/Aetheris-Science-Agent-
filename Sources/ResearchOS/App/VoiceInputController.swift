import Foundation
import Speech
import AVFoundation

/// 按住说话式语音输入：只做本地语音转写，不保存音频。
/// 识别结果实时回填输入框，松手后由用户确认发送（避免误执行命令）。
@MainActor
final class VoiceInputController: NSObject, ObservableObject {
    @Published private(set) var isListening = false
    @Published private(set) var transcript = ""
    @Published var errorMessage: String?

    private var recognizer: SFSpeechRecognizer?
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private var task: SFSpeechRecognitionTask?
    private let audioEngine = AVAudioEngine()

    override init() {
        recognizer = SFSpeechRecognizer(locale: Locale(identifier: "zh-CN"))
        super.init()
    }

    func toggle() {
        if isListening { stop() } else { start() }
    }

    func start() {
        guard !isListening else { return }
        errorMessage = nil
        guard let recognizer, recognizer.isAvailable else {
            errorMessage = "当前系统没有可用的中文语音识别。可改用文字输入。"
            return
        }
        SFSpeechRecognizer.requestAuthorization { [weak self] status in
            Task { @MainActor in
                guard let self else { return }
                guard status == .authorized else {
                    self.errorMessage = "未获得语音识别权限，可在系统设置 → 隐私与安全性 → 语音识别中开启。"
                    return
                }
                self.beginRecording(recognizer: recognizer)
            }
        }
    }

    private func beginRecording(recognizer: SFSpeechRecognizer) {
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized:
            break
        case .notDetermined:
            AVCaptureDevice.requestAccess(for: .audio) { [weak self] granted in
                Task { @MainActor in
                    if granted { self?.beginRecording(recognizer: recognizer) }
                    else { self?.errorMessage = "未获得麦克风权限，可在系统设置 → 隐私与安全性 → 麦克风中开启。" }
                }
            }
            return
        default:
            errorMessage = "未获得麦克风权限，可在系统设置 → 隐私与安全性 → 麦克风中开启。"
            return
        }

        do {
            // macOS 没有 AVAudioSession；AVAudioEngine 直接使用默认输入设备。
            let request = SFSpeechAudioBufferRecognitionRequest()
            request.shouldReportPartialResults = true
            if recognizer.supportsOnDeviceRecognition {
                request.requiresOnDeviceRecognition = true
            }
            self.request = request
            self.transcript = ""

            let input = audioEngine.inputNode
            let format = input.outputFormat(forBus: 0)
            input.removeTap(onBus: 0)
            input.installTap(onBus: 0, bufferSize: 1024, format: format) { buffer, _ in
                request.append(buffer)
            }
            audioEngine.prepare()
            try audioEngine.start()
            isListening = true

            task = recognizer.recognitionTask(with: request) { [weak self] result, error in
                Task { @MainActor in
                    guard let self else { return }
                    if let result {
                        self.transcript = result.bestTranscription.formattedString
                    }
                    if error != nil || result?.isFinal == true {
                        self.finishRecording()
                    }
                }
            }
        } catch {
            errorMessage = "无法启动录音：\(error.localizedDescription)"
            finishRecording()
        }
    }

    func stop() {
        guard isListening || audioEngine.isRunning else { return }
        request?.endAudio()
        task?.finish()
        finishRecording()
    }

    private func finishRecording() {
        if audioEngine.isRunning {
            audioEngine.stop()
            audioEngine.inputNode.removeTap(onBus: 0)
        }
        request = nil
        task = nil
        isListening = false
    }
}
