import Foundation
import Observation
import AVFoundation
import UIKit

@MainActor
@Observable
final class StudyAppModel {
    var settings = AppSettings.default
    var pendingCourseware: [ImportedCourseware] = []
    var activeSession: ClassSession?
    var currentCourse: CourseInstance?
    var nextCourse: CourseInstance?
    var selfCheckReport: SelfCheckReport?
    var statusMessage = "Ready"
    var stagedQuestionImageDataURL: String?
    var latestAnswerIsPlaying = false
    var isRecordingClassAudio = false
    var isSubmittingQuestion = false
    var isSynthesizingTTS = false
    var synthesizingTTSTurnID: String?
    var diagnosticLogs: [AppLogEntry] = []
    var exportedLogURL: URL?
    var exportedASRTextURL: URL?
    var exportedRecordingsZipURL: URL?
    var isHandlingPencilAction = false

    private var questionCounter = 0
    private let mockBackend: StudyBackend
    private let liveBackend: StudyBackend
    private let audioPlayer = AnswerAudioPlayer()
    private let recorder = SegmentedAudioRecorder()
    private var autoRetryTask: Task<Void, Never>?

    init(
        mockBackend: StudyBackend = MockStudyBackend(),
        liveBackend: StudyBackend = DashScopeHTTPStudyBackend()
    ) {
        self.mockBackend = mockBackend
        self.liveBackend = liveBackend
        recorder.onSegmentReady = { [weak self] url in
            Task { @MainActor in
                await self?.handleRecordedSegment(url)
            }
        }
        refreshSchedule()
    }

    func refreshSchedule(now: Date = Date()) {
        let snapshot = Spring2026Schedule.currentAndNext(now: now)
        currentCourse = snapshot.current
        nextCourse = snapshot.next
        appendLog(category: "schedule", message: "Refreshed schedule snapshot.", metadata: [
            "currentCourse": snapshot.current?.courseName ?? "",
            "nextCourse": snapshot.next?.courseName ?? ""
        ])
    }

    func startClass(now: Date = Date(), enableRecording: Bool = true) {
        let baseInstance = currentCourse ?? nextCourse ?? fallbackInstance(now: now)
        activeSession = ClassSession(
            id: UUID(),
            instance: baseInstance,
            startedAt: now,
            selectedQuestionModel: .plus,
            courseware: pendingCourseware,
            asrSegments: [],
            qaTurns: [],
            pendingQuestion: "",
            latestAnswerAudioFileName: nil,
            latestAnswerAudioURL: nil
        )
        beginAutoRetryLoop()
        if enableRecording {
            Task {
                startRecordingIfPossible()
            }
        }
        statusMessage = "Class started: \(baseInstance.courseName)"
        appendLog(category: "class", message: "Started class session.", metadata: [
            "courseName": baseInstance.courseName,
            "coursewareCount": "\(pendingCourseware.count)",
            "recordingEnabled": enableRecording ? "true" : "false"
        ])
    }

    func endClass() {
        recorder.stop()
        autoRetryTask?.cancel()
        autoRetryTask = nil
        isRecordingClassAudio = false
        activeSession = nil
        pendingCourseware = []
        stagedQuestionImageDataURL = nil
        statusMessage = "Class session ended."
        appendLog(category: "class", message: "Ended class session.", metadata: [:])
    }

    func addMockCourseware(kind: CoursewareKind) {
        let text: String
        switch kind {
        case .pdf:
            text = "PDF lecture notes placeholder.\nPI3K-AKT-FOXO signaling summary."
        case .pptx:
            text = "PPTX slide deck placeholder.\nLecture slide bullet one.\nLecture slide bullet two."
        }
        pendingCourseware.append(
            ImportedCourseware(
                id: UUID(),
                url: URL(filePath: "/mock/\(kind.rawValue)_\(pendingCourseware.count + 1).\(kind.rawValue)"),
                kind: kind,
                importedAt: Date(),
                extractedText: text
            )
        )
        statusMessage = "Added mock \(kind.rawValue.uppercased()) courseware."
    }

    func loadRealCellBiologyFixture() {
        let fixture = FixtureLoader.loadCellBiologyTextFixture()

        pendingCourseware = [
            ImportedCourseware(
                id: UUID(),
                url: URL(filePath: "/fixture/cellbio_microtubules_ch18.txt"),
                kind: .pdf,
                importedAt: Date(),
                extractedText: fixture.coursewareText
            )
        ]

        startClass(now: Date(), enableRecording: false)

        guard var session = activeSession else {
            statusMessage = "Failed to create fixture session."
            return
        }

        session.instance = CourseInstance(
            id: "fixture-cellbio-20260507",
            courseID: 11,
            courseName: "细胞生物学A",
            classDate: Date(),
            weekday: 4,
            startAt: Date(),
            endAt: Date().addingTimeInterval(2 * 60 * 60),
            location: "黄朝阳楼 G栋213"
        )
        session.asrSegments = fixture.asrTexts.enumerated().map { index, text in
            ASRSegment(
                id: UUID(),
                createdAt: Date().addingTimeInterval(Double(index) * 180),
                localURL: URL(filePath: "/fixture/cellbio_asr_00\(index + 1).txt"),
                transcriptText: text,
                status: .uploaded
            )
        }
        activeSession = session
        statusMessage = "Loaded built-in Cell Biology sample with 1 courseware file and 3 ASR segments."
    }

    func importCourseware(from url: URL) {
        let started = url.startAccessingSecurityScopedResource()
        defer {
            if started {
                url.stopAccessingSecurityScopedResource()
            }
        }

        do {
            let text = try DocumentExtractor.extractText(from: url)
            let kind: CoursewareKind = url.pathExtension.lowercased() == "pptx" ? .pptx : .pdf
            pendingCourseware.append(
                ImportedCourseware(
                    id: UUID(),
                    url: url,
                    kind: kind,
                    importedAt: Date(),
                    extractedText: text
                )
            )
            statusMessage = "Imported \(url.lastPathComponent)"
            appendLog(category: "courseware", message: "Imported courseware.", metadata: [
                "fileName": url.lastPathComponent,
                "kind": kind.rawValue,
                "textLength": "\(text.count)"
            ])
        } catch {
            statusMessage = "Import failed: \(error.localizedDescription)"
            appendLog(category: "courseware", level: .error, message: "Import failed.", metadata: [
                "fileName": url.lastPathComponent,
                "error": error.localizedDescription
            ])
        }
    }

    func attachQuestionImage(from url: URL) {
        let started = url.startAccessingSecurityScopedResource()
        defer {
            if started {
                url.stopAccessingSecurityScopedResource()
            }
        }

        do {
            let originalData = try Data(contentsOf: url)
            let originalMime = imageMimeType(for: url.pathExtension.lowercased())
            let prepared = prepareQuestionImagePayload(data: originalData, fallbackMimeType: originalMime)
            stagedQuestionImageDataURL = "data:\(prepared.mimeType);base64,\(prepared.data.base64EncodedString())"
            statusMessage = "Attached image: \(url.lastPathComponent)"
            appendLog(category: "image", message: "Attached question image.", metadata: [
                "fileName": url.lastPathComponent,
                "originalMimeType": originalMime,
                "preparedMimeType": prepared.mimeType,
                "originalByteCount": "\(originalData.count)",
                "preparedByteCount": "\(prepared.data.count)"
            ])
        } catch {
            statusMessage = "Attach image failed: \(error.localizedDescription)"
            appendLog(category: "image", level: .error, message: "Attach question image failed.", metadata: [
                "fileName": url.lastPathComponent,
                "error": error.localizedDescription
            ])
        }
    }

    func attachQuestionImage(data: Data, mimeType: String, displayName: String) {
        let prepared = prepareQuestionImagePayload(data: data, fallbackMimeType: mimeType)
        stagedQuestionImageDataURL = "data:\(prepared.mimeType);base64,\(prepared.data.base64EncodedString())"
        statusMessage = "Attached image: \(displayName)"
        appendLog(category: "image", message: "Attached question image from picker.", metadata: [
            "displayName": displayName,
            "originalMimeType": mimeType,
            "preparedMimeType": prepared.mimeType,
            "originalByteCount": "\(data.count)",
            "preparedByteCount": "\(prepared.data.count)"
        ])
    }

    func clearAttachedQuestionImage() {
        stagedQuestionImageDataURL = nil
        statusMessage = "Cleared attached image."
        appendLog(category: "image", message: "Cleared attached question image.", metadata: [:])
    }

    func appendOfflineSegmentSample() {
        guard var session = activeSession else { return }
        session.asrSegments.append(
            ASRSegment(
                id: UUID(),
                createdAt: Date(),
                localURL: URL(filePath: "/mock/segment_\(session.asrSegments.count + 1).m4a"),
                transcriptText: "",
                status: .queuedOffline
            )
        )
        activeSession = session
        statusMessage = "Queued one offline 3-minute segment."
    }

    func retryQueuedASR(language: String = "zh") async {
        if isSubmittingQuestion || isSynthesizingTTS {
            appendLog(category: "asr", message: "Skipped queued ASR retry because higher-priority request is in flight.", metadata: [
                "isSubmittingQuestion": isSubmittingQuestion ? "true" : "false",
                "isSynthesizingTTS": isSynthesizingTTS ? "true" : "false"
            ])
            return
        }
        guard var session = activeSession else { return }
        var updatedSegments = session.asrSegments
        for index in updatedSegments.indices where updatedSegments[index].status == .queuedOffline || updatedSegments[index].status == .waitingUpload {
            guard let localURL = updatedSegments[index].localURL else { continue }
            do {
                let result = try await backend.transcribeSegment(settings: settings, segmentFileURL: localURL, language: language)
                updatedSegments[index].transcriptText = result.text
                updatedSegments[index].status = .uploaded
            } catch {
                updatedSegments[index].status = .failed
            }
        }
        session.asrSegments = updatedSegments
        activeSession = session
        statusMessage = "Retried queued ASR segments."
        appendLog(category: "asr", message: "Retried queued ASR segments.", metadata: [
            "segmentCount": "\(updatedSegments.count)"
        ])
    }

    func pauseClassRecording() {
        recorder.pause()
        isRecordingClassAudio = false
        statusMessage = "Recording paused."
        appendLog(category: "recording", message: "Recording paused.", metadata: [:])
    }

    func resumeClassRecording() {
        guard activeSession != nil else { return }
        startRecordingIfPossible()
    }

    func askCurrentQuestion() async {
        guard var session = activeSession else { return }
        let rawQuestion = session.pendingQuestion.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !rawQuestion.isEmpty else {
            statusMessage = "Question is empty."
            return
        }
        guard !isSubmittingQuestion else {
            statusMessage = "A question is already in flight."
            return
        }

        questionCounter += 1
        let questionID = String(format: "Q-%04d", questionCounter)
        let prompt = PromptComposer.buildPrompt(questionID: questionID, rawQuestion: rawQuestion, session: session)
        var requestImageDataURL = stagedQuestionImageDataURL
        var requestData = try? backend.buildQuestionRequestData(
            settings: settings,
            model: session.selectedQuestionModel,
            prompt: prompt,
            imageDataURL: requestImageDataURL,
            stream: true
        )
        let placeholderTurn = QATurn(
            id: questionID,
            createdAt: Date(),
            question: rawQuestion,
            referenceIDs: prompt.referenceIDs,
            answer: "正在连接 DashScope…",
            attachedImageDataURL: requestImageDataURL,
            status: .pending,
            ttsAudioFileName: nil,
            ttsAudioURL: nil
        )
        session.qaTurns.append(placeholderTurn)
        session.pendingQuestion = ""
        activeSession = session
        isSubmittingQuestion = true
        statusMessage = "Sending \(questionID) to DashScope..."
        let startedAt = Date()
        appendLog(category: "qa", message: "Sending question.", metadata: [
            "questionID": questionID,
            "model": session.selectedQuestionModel.dashScopeModelName,
            "hasImage": requestImageDataURL == nil ? "false" : "true",
            "questionLength": "\(rawQuestion.count)",
            "referenceCount": "\(prompt.referenceIDs.count)",
            "stableContextLength": "\(prompt.stableContext.count)",
            "userPromptLength": "\(prompt.userQuestionPrompt.count)",
            "requestBodyBytes": "\(requestData?.count ?? 0)",
            "coursewareCount": "\(session.courseware.count)",
            "uploadedASRCount": "\(session.asrSegments.filter { !$0.transcriptText.isEmpty }.count)"
        ])

        let onTextDelta: @Sendable (String) async -> Void = { [weak self] deltaText in
            await MainActor.run {
                self?.applyQuestionStreamDelta(questionID: questionID, deltaText: deltaText)
            }
        }

        do {
            let answer: ChatAnswerPayload
            do {
                answer = try await backend.answerQuestionStream(
                    settings: settings,
                    model: session.selectedQuestionModel,
                    prompt: prompt,
                    imageDataURL: requestImageDataURL,
                    onTextDelta: onTextDelta
                )
            } catch {
                if let currentImage = requestImageDataURL,
                   shouldRetryQuestionWithSmallerImage(after: error),
                   let reduced = reduceQuestionImageDataURLForRetry(currentImage) {
                    requestImageDataURL = reduced.dataURL
                    requestData = try? backend.buildQuestionRequestData(
                        settings: settings,
                        model: session.selectedQuestionModel,
                        prompt: prompt,
                        imageDataURL: requestImageDataURL,
                        stream: true
                    )
                    appendLog(category: "qa", message: "Retrying question with smaller attached image.", metadata: [
                        "questionID": questionID,
                        "retryReason": error.localizedDescription,
                        "retryPreparedMimeType": reduced.mimeType,
                        "retryPreparedByteCount": "\(reduced.byteCount)",
                        "retryRequestBodyBytes": "\(requestData?.count ?? 0)"
                    ])
                    answer = try await backend.answerQuestionStream(
                        settings: settings,
                        model: session.selectedQuestionModel,
                        prompt: prompt,
                        imageDataURL: requestImageDataURL,
                        onTextDelta: onTextDelta
                    )
                } else if shouldFallbackToNonStreaming(after: error) {
                    appendLog(category: "qa", message: "Streaming failed, retrying with non-stream response.", metadata: [
                        "questionID": questionID,
                        "fallbackReason": error.localizedDescription
                    ])
                    applyQuestionStreamDelta(questionID: questionID, deltaText: "\n\n[流式解析失败，正在回退普通响应…]")
                    answer = try await backend.answerQuestion(
                        settings: settings,
                        model: session.selectedQuestionModel,
                        prompt: prompt,
                        imageDataURL: requestImageDataURL
                    )
                } else {
                    throw error
                }
            }
            guard var latestSession = activeSession,
                  let index = latestSession.qaTurns.firstIndex(where: { $0.id == questionID }) else {
                isSubmittingQuestion = false
                statusMessage = "Question \(questionID) completed, but local session state was missing."
                return
            }
            latestSession.qaTurns[index].answer = answer.answerText
            latestSession.qaTurns[index].status = .answered
            activeSession = latestSession
            stagedQuestionImageDataURL = nil
            statusMessage = "Answered \(questionID)"
            appendLog(category: "qa", message: "Question answered.", metadata: [
                "questionID": questionID,
                "durationSeconds": String(format: "%.2f", Date().timeIntervalSince(startedAt)),
                "answerLength": "\(answer.answerText.count)",
                "responsePreview": String(answer.rawResponsePreview.prefix(240))
            ].merging(answer.debugInfo) { current, _ in current })
        } catch {
            guard var latestSession = activeSession,
                  let index = latestSession.qaTurns.firstIndex(where: { $0.id == questionID }) else {
                isSubmittingQuestion = false
                statusMessage = "Question failed: \(error.localizedDescription)"
                return
            }
            latestSession.qaTurns[index].status = .failed
            latestSession.qaTurns[index].answer = "请求失败：\(error.localizedDescription)"
            activeSession = latestSession
            statusMessage = "Question failed: \(error.localizedDescription)"
            appendLog(category: "qa", level: .error, message: "Question failed.", metadata: [
                "questionID": questionID,
                "durationSeconds": String(format: "%.2f", Date().timeIntervalSince(startedAt)),
                "error": error.localizedDescription
            ])
        }
        isSubmittingQuestion = false
    }

    func synthesizeAnswer(turnID: String? = nil) async {
        guard var session = activeSession else {
            statusMessage = "No answer available for TTS."
            return
        }
        guard !isSynthesizingTTS else {
            statusMessage = "TTS is already in flight."
            return
        }

        let targetTurn: QATurn?
        if let turnID {
            targetTurn = session.qaTurns.first(where: { $0.id == turnID })
        } else {
            targetTurn = session.qaTurns.last
        }

        guard let targetTurn else {
            statusMessage = "No answer available for TTS."
            return
        }
        guard targetTurn.status == .answered else {
            statusMessage = "Selected question is not ready for TTS."
            return
        }

        isSynthesizingTTS = true
        synthesizingTTSTurnID = targetTurn.id
        statusMessage = "Synthesizing TTS for \(targetTurn.id)..."
        let startedAt = Date()
        appendLog(category: "tts", message: "Started TTS synthesis.", metadata: [
            "turnID": targetTurn.id,
            "answerLength": "\(targetTurn.answer.count)",
            "ttsModel": settings.ttsModel,
            "ttsVoice": settings.ttsVoice
        ])

        do {
            let tts = try await backend.synthesizeLatestAnswer(
                settings: settings,
                questionID: targetTurn.id,
                text: targetTurn.answer
            )
            let audioURL = try writeTTSAudioToTemporaryFile(tts)
            if let index = session.qaTurns.firstIndex(where: { $0.id == targetTurn.id }) {
                session.qaTurns[index].ttsAudioFileName = tts.fileName
                session.qaTurns[index].ttsAudioURL = audioURL
            }
            session.latestAnswerAudioFileName = tts.fileName
            session.latestAnswerAudioURL = audioURL
            activeSession = session
            latestAnswerIsPlaying = false
            statusMessage = "Synthesized TTS for \(targetTurn.id)."
            appendLog(category: "tts", message: "Synthesized TTS successfully.", metadata: [
                "turnID": targetTurn.id,
                "durationSeconds": String(format: "%.2f", Date().timeIntervalSince(startedAt)),
                "fileName": tts.fileName,
                "format": tts.format,
                "localPath": audioURL.path,
                "byteCount": "\(tts.audioData.count)"
            ].merging(tts.debugInfo) { current, _ in current })
        } catch {
            statusMessage = "TTS failed: \(error.localizedDescription)"
            appendLog(category: "tts", level: .error, message: "TTS synthesis failed.", metadata: [
                "turnID": targetTurn.id,
                "durationSeconds": String(format: "%.2f", Date().timeIntervalSince(startedAt)),
                "error": error.localizedDescription
            ])
        }
        isSynthesizingTTS = false
        synthesizingTTSTurnID = nil
    }

    func playAnswerAudio(turnID: String? = nil) {
        if let turnID {
            guard selectAudioTurn(turnID: turnID) else {
                statusMessage = "No TTS audio is available for \(turnID)."
                appendLog(category: "playback", level: .error, message: "Requested playback for turn without local audio.", metadata: [
                    "turnID": turnID
                ])
                return
            }
        }
        playLatestAnswerAudio()
    }

    func playLatestAnswerAudio() {
        guard let url = activeSession?.latestAnswerAudioURL else {
            statusMessage = "No audio file available."
            appendLog(category: "playback", level: .error, message: "Playback requested with no audio file.", metadata: [:])
            return
        }
        do {
            try audioPlayer.play(url: url)
            latestAnswerIsPlaying = true
            statusMessage = "Playing latest answer audio."
            appendLog(category: "playback", message: "Started audio playback.", metadata: [
                "localPath": url.path,
                "fileExtension": url.pathExtension
            ])
        } catch {
            statusMessage = "Playback failed: \(error.localizedDescription)"
            appendLog(category: "playback", level: .error, message: "Audio playback failed.", metadata: [
                "localPath": url.path,
                "fileExtension": url.pathExtension,
                "error": error.localizedDescription
            ])
        }
    }

    func pauseLatestAnswerAudio() {
        audioPlayer.pause()
        latestAnswerIsPlaying = false
        statusMessage = "Paused latest answer audio."
        appendLog(category: "playback", message: "Paused audio playback.", metadata: [:])
    }

    func rewindLatestAnswerAudioBy15Seconds() {
        audioPlayer.seekBackward(seconds: 15)
        statusMessage = "Rewound latest answer audio by 15 seconds."
        appendLog(category: "playback", message: "Rewound latest answer audio.", metadata: [
            "seconds": "15"
        ])
    }

    func handlePencilSqueeze(turnID: String?) async {
        guard !isHandlingPencilAction else { return }
        isHandlingPencilAction = true
        defer { isHandlingPencilAction = false }

        appendLog(category: "pencil", message: "Received Pencil squeeze.", metadata: [
            "turnID": turnID ?? ""
        ])

        guard let turnID else {
            statusMessage = "No selected answer for Pencil action."
            appendLog(category: "pencil", level: .error, message: "Pencil squeeze ignored because no turn is selected.", metadata: [:])
            return
        }

        if hasLocalTTSAudio(for: turnID) {
            if latestAnswerIsPlaying {
                pauseLatestAnswerAudio()
            } else {
                playAnswerAudio(turnID: turnID)
            }
        } else {
            await synthesizeAnswer(turnID: turnID)
        }
    }

    func handlePencilDoubleTap(turnID: String?) async {
        guard !isHandlingPencilAction else { return }
        isHandlingPencilAction = true
        defer { isHandlingPencilAction = false }

        appendLog(category: "pencil", message: "Received Pencil double tap.", metadata: [
            "turnID": turnID ?? ""
        ])

        guard let turnID, hasLocalTTSAudio(for: turnID) else {
            statusMessage = "No local TTS audio is ready for Pencil double tap."
            appendLog(category: "pencil", level: .error, message: "Pencil double tap ignored because no local TTS audio exists.", metadata: [
                "turnID": turnID ?? ""
            ])
            return
        }

        _ = selectAudioTurn(turnID: turnID)
        pauseLatestAnswerAudio()
        try? await Task.sleep(for: .seconds(2))
        rewindLatestAnswerAudioBy15Seconds()
        playLatestAnswerAudio()
    }

    func runSelfCheck() async {
        let previousUseMockBackend = settings.useMockBackend
        settings.useMockBackend = true
        let report = await SelfCheckRunner.run(with: self, backend: mockBackend)
        settings.useMockBackend = previousUseMockBackend
        selfCheckReport = report
        statusMessage = "Self-check complete: \(report.summaryLine)"
    }

    func previewCacheRequest() -> String {
        guard let session = activeSession else {
            return "No active session."
        }
        let nextID = String(format: "Q-%04d", questionCounter + 1)
        let prompt = PromptComposer.buildPrompt(questionID: nextID, rawQuestion: session.pendingQuestion.isEmpty ? "测试问题" : session.pendingQuestion, session: session)
        do {
            let data = try backend.buildQuestionRequestData(
                settings: settings,
                model: session.selectedQuestionModel,
                prompt: prompt,
                imageDataURL: stagedQuestionImageDataURL,
                stream: false
            )
            return String(decoding: data, as: UTF8.self)
        } catch {
            return "Failed to build request: \(error.localizedDescription)"
        }
    }

    func prepareDiagnosticLogExport() {
        do {
            exportedLogURL = try buildDiagnosticLogFile()
            statusMessage = "Diagnostic log exported."
            appendLog(category: "diagnostic", message: "Prepared diagnostic log export.", metadata: [
                "localPath": exportedLogURL?.path ?? "",
                "entryCount": "\(diagnosticLogs.count)"
            ])
        } catch {
            statusMessage = "Log export failed: \(error.localizedDescription)"
            appendLog(category: "diagnostic", level: .error, message: "Diagnostic log export failed.", metadata: [
                "error": error.localizedDescription
            ])
        }
    }

    func prepareASRTextExport() {
        do {
            exportedASRTextURL = try buildASRTranscriptFile()
            statusMessage = "ASR text exported."
            appendLog(category: "export", message: "Prepared ASR text export.", metadata: [
                "localPath": exportedASRTextURL?.path ?? ""
            ])
        } catch {
            statusMessage = "ASR text export failed: \(error.localizedDescription)"
            appendLog(category: "export", level: .error, message: "ASR text export failed.", metadata: [
                "error": error.localizedDescription
            ])
        }
    }

    func prepareRecordingExport() {
        do {
            exportedRecordingsZipURL = try buildRecordingExportZip()
            statusMessage = "Recordings exported as ZIP."
            appendLog(category: "export", message: "Prepared recording export.", metadata: [
                "localPath": exportedRecordingsZipURL?.path ?? ""
            ])
        } catch {
            statusMessage = "Recording export failed: \(error.localizedDescription)"
            appendLog(category: "export", level: .error, message: "Recording export failed.", metadata: [
                "error": error.localizedDescription
            ])
        }
    }

    private func fallbackInstance(now: Date) -> CourseInstance {
        CourseInstance(
            id: "manual-\(Int(now.timeIntervalSince1970))",
            courseID: 0,
            courseName: "手动课堂",
            classDate: now,
            weekday: Calendar(identifier: .gregorian).component(.weekday, from: now),
            startAt: now,
            endAt: now.addingTimeInterval(90 * 60),
            location: ""
        )
    }

    private var backend: StudyBackend {
        settings.useMockBackend ? mockBackend : liveBackend
    }

    private func applyQuestionStreamDelta(questionID: String, deltaText: String) {
        guard var session = activeSession,
              let index = session.qaTurns.firstIndex(where: { $0.id == questionID }) else {
            return
        }
        let previous = session.qaTurns[index].answer
        if previous == "正在连接 DashScope…" || previous == "正在等待首个 token…" {
            session.qaTurns[index].answer = deltaText
            statusMessage = "Streaming \(questionID)..."
        } else {
            session.qaTurns[index].answer += deltaText
        }
        activeSession = session
    }

    private func selectAudioTurn(turnID: String) -> Bool {
        guard var session = activeSession,
              let index = session.qaTurns.firstIndex(where: { $0.id == turnID }),
              let audioURL = session.qaTurns[index].ttsAudioURL else {
            return false
        }
        session.latestAnswerAudioFileName = session.qaTurns[index].ttsAudioFileName
        session.latestAnswerAudioURL = audioURL
        activeSession = session
        return true
    }

    private func hasLocalTTSAudio(for turnID: String) -> Bool {
        guard let session = activeSession,
              let turn = session.qaTurns.first(where: { $0.id == turnID }),
              let url = turn.ttsAudioURL else {
            return false
        }
        return FileManager.default.fileExists(atPath: url.path)
    }

    private func appendLog(
        category: String,
        level: AppLogEntry.Level = .info,
        message: String,
        metadata: [String: String]
    ) {
        diagnosticLogs.append(
            AppLogEntry(
                id: UUID(),
                createdAt: Date(),
                category: category,
                level: level,
                message: message,
                metadata: metadata
            )
        )
        if diagnosticLogs.count > 400 {
            diagnosticLogs.removeFirst(diagnosticLogs.count - 400)
        }
    }

    private func imageMimeType(for ext: String) -> String {
        switch ext {
        case "png":
            return "image/png"
        case "jpg", "jpeg":
            return "image/jpeg"
        case "webp":
            return "image/webp"
        case "heic", "heif":
            return "image/heic"
        default:
            return "application/octet-stream"
        }
    }

    private func prepareQuestionImagePayload(data: Data, fallbackMimeType: String) -> (data: Data, mimeType: String) {
        prepareQuestionImagePayload(
            data: data,
            fallbackMimeType: fallbackMimeType,
            maxUploadBytes: 1_200_000,
            maxDimension: 1800,
            qualities: [0.9, 0.82, 0.74, 0.64, 0.54],
            fallbackJPEGQuality: 0.28
        )
    }

    private func prepareQuestionImagePayload(
        data: Data,
        fallbackMimeType: String,
        maxUploadBytes: Int,
        maxDimension: CGFloat,
        qualities: [CGFloat],
        fallbackJPEGQuality: CGFloat
    ) -> (data: Data, mimeType: String) {

        guard let image = UIImage(data: data) else {
            return (data, fallbackMimeType)
        }

        let originalSize = image.size
        let largestSide = max(originalSize.width, originalSize.height)
        let scale = largestSide > maxDimension ? (maxDimension / largestSide) : 1
        let targetSize = CGSize(
            width: max(1, floor(originalSize.width * scale)),
            height: max(1, floor(originalSize.height * scale))
        )

        let renderer = UIGraphicsImageRenderer(size: targetSize)
        let rendered = renderer.image { _ in
            image.draw(in: CGRect(origin: .zero, size: targetSize))
        }

        for quality in qualities {
            if let jpegData = rendered.jpegData(compressionQuality: quality),
               jpegData.count <= maxUploadBytes {
                return (jpegData, "image/jpeg")
            }
        }

        if let smallestJPEG = rendered.jpegData(compressionQuality: fallbackJPEGQuality) {
            return (smallestJPEG, "image/jpeg")
        }

        if let pngData = rendered.pngData() {
            return (pngData, "image/png")
        }

        return (data, fallbackMimeType)
    }

    private func shouldRetryQuestionWithSmallerImage(after error: Error) -> Bool {
        let message = error.localizedDescription
        return message.contains("domain=NSURLErrorDomain") && message.contains("code=-1005")
    }

    private func shouldFallbackToNonStreaming(after error: Error) -> Bool {
        let message = error.localizedDescription.lowercased()
        return message.contains("correct format") || message.contains("isn’t in the correct format")
    }

    private func reduceQuestionImageDataURLForRetry(_ dataURL: String) -> (dataURL: String, mimeType: String, byteCount: Int)? {
        guard let parsed = parseDataURL(dataURL) else {
            return nil
        }
        let reduced = prepareQuestionImagePayload(
            data: parsed.data,
            fallbackMimeType: parsed.mimeType,
            maxUploadBytes: 700_000,
            maxDimension: 1440,
            qualities: [0.82, 0.72, 0.62, 0.52, 0.42],
            fallbackJPEGQuality: 0.32
        )
        let rebuilt = "data:\(reduced.mimeType);base64,\(reduced.data.base64EncodedString())"
        return (rebuilt, reduced.mimeType, reduced.data.count)
    }

    private func parseDataURL(_ dataURL: String) -> (mimeType: String, data: Data)? {
        guard let separator = dataURL.range(of: ";base64,"),
              dataURL.hasPrefix("data:") else {
            return nil
        }
        let mimeType = String(dataURL[dataURL.index(dataURL.startIndex, offsetBy: 5)..<separator.lowerBound])
        let base64Part = String(dataURL[separator.upperBound...])
        guard let data = Data(base64Encoded: base64Part) else {
            return nil
        }
        return (mimeType, data)
    }

    private func writeTTSAudioToTemporaryFile(_ payload: TTSPayload) throws -> URL {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("llmstudy_ipados_tts", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let fileURL = directory.appendingPathComponent(payload.fileName)

        if payload.format == "pcm" {
            let wavData = wrapPCMAsWAV(payload.audioData, sampleRate: payload.sampleRate ?? 24_000)
            try wavData.write(to: fileURL.deletingPathExtension().appendingPathExtension("wav"), options: .atomic)
            return fileURL.deletingPathExtension().appendingPathExtension("wav")
        }

        try payload.audioData.write(to: fileURL, options: .atomic)
        return fileURL
    }

    private func buildDiagnosticLogFile() throws -> URL {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("llmstudy_ipados_logs", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]

        var blocks: [String] = []
        blocks.append("LLMStudy Diagnostic Log")
        blocks.append("Generated: \(formatter.string(from: Date()))")
        blocks.append("Entries: \(diagnosticLogs.count)")
        if let session = activeSession {
            blocks.append("Active Course: \(session.instance.courseName)")
            blocks.append("QA Count: \(session.qaTurns.count)")
            blocks.append("ASR Count: \(session.asrSegments.count)")
        }
        blocks.append("")

        for entry in diagnosticLogs {
            blocks.append(entry.exportLine(using: formatter))
            blocks.append("")
        }

        let fileURL = directory.appendingPathComponent("llmstudy_diagnostic_\(Int(Date().timeIntervalSince1970)).txt")
        try blocks.joined(separator: "\n").write(to: fileURL, atomically: true, encoding: .utf8)
        return fileURL
    }

    private func buildASRTranscriptFile() throws -> URL {
        guard let session = activeSession else {
            throw NSError(domain: "LLMStudyExport", code: 1, userInfo: [NSLocalizedDescriptionKey: "No active class session."])
        }

        let transcriptSegments = session.asrSegments.filter { !$0.transcriptText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        guard !transcriptSegments.isEmpty else {
            throw NSError(domain: "LLMStudyExport", code: 2, userInfo: [NSLocalizedDescriptionKey: "No ASR transcript text is available."])
        }

        let formatter = DateFormatter()
        formatter.timeZone = TimeZone(identifier: "Asia/Shanghai")
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss"

        var lines: [String] = []
        lines.append("Course: \(session.instance.courseName)")
        lines.append("Exported At: \(formatter.string(from: Date()))")
        lines.append("")

        for (index, segment) in transcriptSegments.enumerated() {
            lines.append("=== Segment \(index + 1) ===")
            lines.append("Created At: \(formatter.string(from: segment.createdAt))")
            lines.append("Status: \(segment.status.rawValue)")
            if let localURL = segment.localURL {
                lines.append("Source: \(localURL.lastPathComponent)")
            }
            lines.append("")
            lines.append(segment.transcriptText)
            lines.append("")
        }

        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("llmstudy_exports", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let fileURL = directory.appendingPathComponent("asr_transcript_\(Int(Date().timeIntervalSince1970)).txt")
        try lines.joined(separator: "\n").write(to: fileURL, atomically: true, encoding: .utf8)
        return fileURL
    }

    private func buildRecordingExportZip() throws -> URL {
        guard let session = activeSession else {
            throw NSError(domain: "LLMStudyExport", code: 3, userInfo: [NSLocalizedDescriptionKey: "No active class session."])
        }

        let segmentsWithFiles = session.asrSegments.compactMap { segment -> ASRSegment? in
            guard let url = segment.localURL,
                  FileManager.default.fileExists(atPath: url.path) else {
                return nil
            }
            return segment
        }
        guard !segmentsWithFiles.isEmpty else {
            throw NSError(domain: "LLMStudyExport", code: 4, userInfo: [NSLocalizedDescriptionKey: "No local recording files are available."])
        }

        let root = FileManager.default.temporaryDirectory.appendingPathComponent("llmstudy_recording_exports", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)

        let formatter = DateFormatter()
        formatter.timeZone = TimeZone(identifier: "Asia/Shanghai")
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss"

        var manifestLines: [String] = []
        var archiveEntries: [(path: String, data: Data)] = []
        manifestLines.append("Course: \(session.instance.courseName)")
        manifestLines.append("Exported At: \(formatter.string(from: Date()))")
        manifestLines.append("")

        for (index, segment) in segmentsWithFiles.enumerated() {
            guard let sourceURL = segment.localURL else { continue }
            let ext = sourceURL.pathExtension.isEmpty ? "m4a" : sourceURL.pathExtension
            let targetName = String(format: "segment_%03d.%@", index + 1, ext)
            let audioData = try Data(contentsOf: sourceURL)
            archiveEntries.append((path: targetName, data: audioData))

            manifestLines.append("[\(index + 1)] \(targetName)")
            manifestLines.append("createdAt=\(formatter.string(from: segment.createdAt))")
            manifestLines.append("status=\(segment.status.rawValue)")
            manifestLines.append("originalFile=\(sourceURL.lastPathComponent)")
            manifestLines.append("")
        }

        let manifestData = Data(manifestLines.joined(separator: "\n").utf8)
        archiveEntries.append((path: "manifest.txt", data: manifestData))

        let zipURL = root.appendingPathComponent("recordings_\(Int(Date().timeIntervalSince1970)).zip")
        if FileManager.default.fileExists(atPath: zipURL.path) {
            try FileManager.default.removeItem(at: zipURL)
        }
        try writeStoredZIP(entries: archiveEntries, to: zipURL)
        return zipURL
    }

    private func wrapPCMAsWAV(_ pcmData: Data, sampleRate: Int) -> Data {
        var data = Data()
        let pcmSize = UInt32(pcmData.count)
        let sampleRateValue = UInt32(sampleRate)
        let byteRate = sampleRateValue * 2
        let blockAlign: UInt16 = 2
        let bitsPerSample: UInt16 = 16
        let riffSize = 36 + pcmSize

        data.append("RIFF".data(using: .ascii)!)
        data.append(contentsOf: Swift.withUnsafeBytes(of: riffSize.littleEndian, Array.init))
        data.append("WAVE".data(using: .ascii)!)
        data.append("fmt ".data(using: .ascii)!)
        data.append(contentsOf: Swift.withUnsafeBytes(of: UInt32(16).littleEndian, Array.init))
        data.append(contentsOf: Swift.withUnsafeBytes(of: UInt16(1).littleEndian, Array.init))
        data.append(contentsOf: Swift.withUnsafeBytes(of: UInt16(1).littleEndian, Array.init))
        data.append(contentsOf: Swift.withUnsafeBytes(of: sampleRateValue.littleEndian, Array.init))
        data.append(contentsOf: Swift.withUnsafeBytes(of: byteRate.littleEndian, Array.init))
        data.append(contentsOf: Swift.withUnsafeBytes(of: blockAlign.littleEndian, Array.init))
        data.append(contentsOf: Swift.withUnsafeBytes(of: bitsPerSample.littleEndian, Array.init))
        data.append("data".data(using: .ascii)!)
        data.append(contentsOf: Swift.withUnsafeBytes(of: pcmSize.littleEndian, Array.init))
        data.append(pcmData)
        return data
    }

    private func writeStoredZIP(entries: [(path: String, data: Data)], to url: URL) throws {
        var archive = Data()
        var centralDirectory = Data()
        var localHeaderOffsets: [UInt32] = []

        for entry in entries {
            let fileNameData = Data(entry.path.utf8)
            let crc = crc32(entry.data)
            let compressedSize = UInt32(entry.data.count)
            let uncompressedSize = UInt32(entry.data.count)
            let offset = UInt32(archive.count)
            localHeaderOffsets.append(offset)

            archive.appendUInt32LE(0x04034B50)
            archive.appendUInt16LE(20)
            archive.appendUInt16LE(0)
            archive.appendUInt16LE(0)
            archive.appendUInt16LE(0)
            archive.appendUInt16LE(0)
            archive.appendUInt32LE(crc)
            archive.appendUInt32LE(compressedSize)
            archive.appendUInt32LE(uncompressedSize)
            archive.appendUInt16LE(UInt16(fileNameData.count))
            archive.appendUInt16LE(0)
            archive.append(fileNameData)
            archive.append(entry.data)

            centralDirectory.appendUInt32LE(0x02014B50)
            centralDirectory.appendUInt16LE(20)
            centralDirectory.appendUInt16LE(20)
            centralDirectory.appendUInt16LE(0)
            centralDirectory.appendUInt16LE(0)
            centralDirectory.appendUInt16LE(0)
            centralDirectory.appendUInt16LE(0)
            centralDirectory.appendUInt32LE(crc)
            centralDirectory.appendUInt32LE(compressedSize)
            centralDirectory.appendUInt32LE(uncompressedSize)
            centralDirectory.appendUInt16LE(UInt16(fileNameData.count))
            centralDirectory.appendUInt16LE(0)
            centralDirectory.appendUInt16LE(0)
            centralDirectory.appendUInt16LE(0)
            centralDirectory.appendUInt16LE(0)
            centralDirectory.appendUInt32LE(0)
            centralDirectory.appendUInt32LE(offset)
            centralDirectory.append(fileNameData)
        }

        let centralDirectoryOffset = UInt32(archive.count)
        archive.append(centralDirectory)

        archive.appendUInt32LE(0x06054B50)
        archive.appendUInt16LE(0)
        archive.appendUInt16LE(0)
        archive.appendUInt16LE(UInt16(entries.count))
        archive.appendUInt16LE(UInt16(entries.count))
        archive.appendUInt32LE(UInt32(centralDirectory.count))
        archive.appendUInt32LE(centralDirectoryOffset)
        archive.appendUInt16LE(0)

        try archive.write(to: url, options: .atomic)
    }

    private func crc32(_ data: Data) -> UInt32 {
        var crc: UInt32 = 0xFFFF_FFFF
        for byte in data {
            crc ^= UInt32(byte)
            for _ in 0..<8 {
                if (crc & 1) == 1 {
                    crc = (crc >> 1) ^ 0xEDB8_8320
                } else {
                    crc >>= 1
                }
            }
        }
        return crc ^ 0xFFFF_FFFF
    }

    private func startRecordingIfPossible() {
        do {
            try recorder.start()
            isRecordingClassAudio = true
            statusMessage = "Recording started."
        } catch {
            isRecordingClassAudio = false
            statusMessage = "Recording failed: \(error.localizedDescription)"
        }
    }

    private func handleRecordedSegment(_ url: URL) async {
        guard var session = activeSession else { return }
        let segment = ASRSegment(
            id: UUID(),
            createdAt: Date(),
            localURL: url,
            transcriptText: "",
            status: .waitingUpload
        )
        session.asrSegments.append(segment)
        activeSession = session
        await retryQueuedASR()
    }

    private func beginAutoRetryLoop() {
        autoRetryTask?.cancel()
        autoRetryTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(30))
                await self?.retryQueuedASR()
            }
        }
    }
}

enum SelfCheckRunner {
    @MainActor
    static func run(with model: StudyAppModel, backend: StudyBackend) async -> SelfCheckReport {
        var items: [SelfCheckItem] = []

        let sampleNow = isoDateTime("2026-05-08T14:35:00+08:00")
        let currentAndNext = Spring2026Schedule.currentAndNext(now: sampleNow)
        if currentAndNext.current?.courseName == "生物统计学" {
            items.append(SelfCheckItem(title: "Schedule current course", outcome: .passed, detail: "Matched 生物统计学 at 2026-05-08 14:35."))
        } else {
            items.append(SelfCheckItem(title: "Schedule current course", outcome: .failed, detail: "Expected 生物统计学 at 2026-05-08 14:35."))
        }

        let parsed = QuestionReferenceParser.parse("@Q-0001 这个 pathway 的核心逻辑是什么")
        if parsed.referenceIDs == ["Q-0001"], parsed.questionText == "这个 pathway 的核心逻辑是什么" {
            items.append(SelfCheckItem(title: "Reference parsing", outcome: .passed, detail: "Parsed @Q-0001 correctly."))
        } else {
            items.append(SelfCheckItem(title: "Reference parsing", outcome: .failed, detail: "Failed to parse @Q-0001 style input."))
        }

        let fixture = FixtureLoader.loadCellBiologyTextFixture()
        model.pendingCourseware = [
            ImportedCourseware(
                id: UUID(),
                url: URL(filePath: "/fixture/cellbio_microtubules_ch18.txt"),
                kind: .pdf,
                importedAt: Date(),
                extractedText: fixture.coursewareText
            )
        ]
        model.startClass(now: sampleNow, enableRecording: false)
        if var session = model.activeSession {
            session.instance = CourseInstance(
                id: "fixture-selfcheck-cellbio",
                courseID: 11,
                courseName: "细胞生物学A",
                classDate: sampleNow,
                weekday: 4,
                startAt: sampleNow,
                endAt: sampleNow.addingTimeInterval(2 * 60 * 60),
                location: "黄朝阳楼 G栋213"
            )
            session.asrSegments = fixture.asrTexts.enumerated().map { index, text in
                ASRSegment(
                    id: UUID(),
                    createdAt: sampleNow.addingTimeInterval(Double(index) * 180),
                    localURL: URL(filePath: "/fixture/cellbio_asr_00\(index + 1).txt"),
                    transcriptText: text,
                    status: .uploaded
                )
            }
            model.activeSession = session
        }

        if let session = model.activeSession,
           session.asrSegments.first?.status == .uploaded,
           session.persistentContextText.contains("Chapter 18."),
           session.persistentContextText.contains("微管是三种细胞骨架里直径最粗的") {
            items.append(SelfCheckItem(title: "Persistent context assembly", outcome: .passed, detail: "Courseware and ASR were both included."))
        } else {
            items.append(SelfCheckItem(title: "Persistent context assembly", outcome: .failed, detail: "Persistent context did not include both courseware and ASR."))
        }

        if let session = model.activeSession {
            let prompt = PromptComposer.buildPrompt(questionID: "Q-0001", rawQuestion: "测试缓存布局", session: session)
            if let requestData = try? backend.buildQuestionRequestData(settings: model.settings, model: .plus, prompt: prompt, imageDataURL: nil, stream: false),
               let payload = try? JSONSerialization.jsonObject(with: requestData) as? [String: Any],
               let messages = payload["messages"] as? [[String: Any]],
               messages.count >= 2,
               let stableContextMessage = messages[1]["content"] as? [[String: Any]],
               let firstContent = stableContextMessage.first,
               let cacheControl = firstContent["cache_control"] as? [String: Any],
               let cacheType = cacheControl["type"] as? String,
               let stableText = firstContent["text"] as? String,
               cacheType == "ephemeral",
               stableText == prompt.stableContext {
                items.append(SelfCheckItem(title: "LLMstudy style cache request", outcome: .passed, detail: "Stable context is isolated in a cacheable user message."))
            } else {
                items.append(SelfCheckItem(title: "LLMstudy style cache request", outcome: .failed, detail: "Cacheable stable context message was not built correctly."))
            }
        }

        if var session = model.activeSession {
            session.pendingQuestion = "@Q-0001 当前资料够不够"
            model.activeSession = session
            await model.askCurrentQuestion()
            await model.synthesizeAnswer()
            if let latest = model.activeSession?.qaTurns.last,
               latest.id == "Q-0001",
               model.activeSession?.latestAnswerAudioFileName != nil {
                items.append(SelfCheckItem(title: "QA and TTS path", outcome: .passed, detail: "Question IDs and latest-answer TTS were wired."))
            } else {
                items.append(SelfCheckItem(title: "QA and TTS path", outcome: .failed, detail: "Question ID allocation or TTS linkage failed."))
            }
        }

        return SelfCheckReport(ranAt: Date(), items: items)
    }

    private static func isoDateTime(_ raw: String) -> Date {
        ISO8601DateFormatter().date(from: raw) ?? Date()
    }
}

@MainActor
private final class AnswerAudioPlayer {
    private var player: AVAudioPlayer?

    func play(url: URL) throws {
        if player?.url != url {
            player = try AVAudioPlayer(contentsOf: url)
            player?.prepareToPlay()
        }
        player?.play()
    }

    func pause() {
        player?.pause()
    }

    func seekBackward(seconds: TimeInterval) {
        guard let player else { return }
        player.currentTime = max(0, player.currentTime - seconds)
    }
}

@MainActor
private final class SegmentedAudioRecorder: NSObject {
    var onSegmentReady: ((URL) -> Void)?

    private let segmentDuration: TimeInterval = 180
    private var recorder: AVAudioRecorder?
    private var rotationTask: Task<Void, Never>?

    func start() throws {
        let session = AVAudioSession.sharedInstance()
        try session.setCategory(.playAndRecord, mode: .default, options: [.defaultToSpeaker, .allowBluetoothHFP])
        try session.setActive(true)

        if let recorder, recorder.isRecording {
            return
        }

        try startNewSegment()
        scheduleRotation()
    }

    func pause() {
        recorder?.pause()
        rotationTask?.cancel()
        rotationTask = nil
    }

    func stop() {
        rotationTask?.cancel()
        rotationTask = nil
        recorder?.stop()
        recorder = nil
    }

    private func startNewSegment() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("llmstudy_segments", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let fileURL = directory.appendingPathComponent("segment_\(UUID().uuidString).m4a")
        let settings: [String: Any] = [
            AVFormatIDKey: Int(kAudioFormatMPEG4AAC),
            AVSampleRateKey: 44_100,
            AVNumberOfChannelsKey: 1,
            AVEncoderAudioQualityKey: AVAudioQuality.medium.rawValue
        ]
        recorder = try AVAudioRecorder(url: fileURL, settings: settings)
        recorder?.record()
    }

    private func scheduleRotation() {
        rotationTask?.cancel()
        rotationTask = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                try? await Task.sleep(for: .seconds(self.segmentDuration))
                self.rotateSegment()
            }
        }
    }

    private func rotateSegment() {
        guard let oldRecorder = recorder else { return }
        let finishedURL = oldRecorder.url
        oldRecorder.stop()
        onSegmentReady?(finishedURL)
        do {
            try startNewSegment()
        } catch {
        }
    }
}

private extension Data {
    mutating func appendUInt16LE(_ value: UInt16) {
        append(contentsOf: Swift.withUnsafeBytes(of: value.littleEndian, Array.init))
    }

    mutating func appendUInt32LE(_ value: UInt32) {
        append(contentsOf: Swift.withUnsafeBytes(of: value.littleEndian, Array.init))
    }
}
