import SwiftUI
import PhotosUI
import UniformTypeIdentifiers
import UIKit

public struct LLMStudyPadRootView: View {
    @State private var appModel = StudyAppModel()

    public init() {}

    public var body: some View {
        DashboardView(model: appModel)
    }
}

struct DashboardView: View {
    @Bindable var model: StudyAppModel
    @State private var showSettings = false
    @State private var showCoursewareImporter = false

    var body: some View {
        NavigationStack {
            Group {
                if let session = model.activeSession {
                    SessionView(model: model, session: session)
                } else {
                    ScrollView {
                        VStack(spacing: 22) {
                            header
                            scheduleCards
                            coursewarePanel
                            actionPanel
                            selfCheckPanel
                        }
                        .padding(24)
                    }
                    .background(dashboardBackground)
                }
            }
            .toolbar(.hidden, for: .navigationBar)
            .sheet(isPresented: $showSettings) {
                SettingsView(settings: $model.settings)
            }
            .fileImporter(
                isPresented: $showCoursewareImporter,
                allowedContentTypes: allowedCoursewareTypes,
                allowsMultipleSelection: true
            ) { result in
                switch result {
                case let .success(urls):
                    for url in urls {
                        model.importCourseware(from: url)
                    }
                case let .failure(error):
                    model.statusMessage = "Importer failed: \(error.localizedDescription)"
                }
            }
        }
        .preferredColorScheme(.dark)
        .task {
            model.refreshSchedule()
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 10) {
                    Text("课堂实时录音 + 问答")
                        .font(.system(size: 36, weight: .bold, design: .rounded))
                    Text("首页只负责开课和预载，真正的回答会在课堂主画布直接展示。")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button("Settings") {
                    showSettings = true
                }
                .buttonStyle(.borderedProminent)
            }

            Text(model.statusMessage)
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var scheduleCards: some View {
        HStack(alignment: .top, spacing: 16) {
            classCard(title: "本节课信息", instance: model.currentCourse)
            classCard(title: "下节课信息", instance: model.nextCourse)
        }
    }

    private func classCard(title: String, instance: CourseInstance?) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title)
                .font(.headline)
            if let instance {
                Text(instance.courseName)
                    .font(.title3.weight(.semibold))
                Text(timeLine(for: instance))
                    .foregroundStyle(.secondary)
                if !instance.location.isEmpty {
                    Text(instance.location)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            } else {
                Text("无匹配课程")
                    .foregroundStyle(.secondary)
            }
        }
        .padding(20)
        .frame(maxWidth: .infinity, minHeight: 150, alignment: .topLeading)
        .studyGlassCard()
    }

    private var coursewarePanel: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("课件预载")
                .font(.headline)
            Text("V1 支持开始上课前导入 PDF 或 PPTX，也允许空课件直接开课。内置样例已写死在源码里，不需要额外资源文件。")
                .foregroundStyle(.secondary)

            HStack(spacing: 12) {
                Button("导入 PDF / PPTX") {
                    showCoursewareImporter = true
                }
                .buttonStyle(.borderedProminent)

                Button("载入内置课堂样例") {
                    model.loadRealCellBiologyFixture()
                }
                .buttonStyle(.bordered)
            }

            if model.pendingCourseware.isEmpty {
                Text("当前未预载课件")
                    .foregroundStyle(.secondary)
            } else {
                ForEach(model.pendingCourseware) { item in
                    HStack(spacing: 10) {
                        Text(item.kind.rawValue.uppercased())
                            .font(.caption2.weight(.bold))
                            .padding(.horizontal, 8)
                            .padding(.vertical, 5)
                            .background(Color.white.opacity(0.08), in: Capsule())
                        Text(item.url.lastPathComponent)
                            .font(.callout.monospaced())
                            .lineLimit(1)
                    }
                }
            }
        }
        .padding(20)
        .frame(maxWidth: .infinity, alignment: .leading)
        .studyGlassCard()
    }

    private var actionPanel: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("开始上课")
                .font(.headline)
            Text("进入会话后即开启课堂工作台：录音、ASR、问答、附图提问和最近回答 TTS 都在那里完成。")
                .foregroundStyle(.secondary)

            HStack(spacing: 12) {
                Button("开始上课") {
                    model.startClass()
                }
                .buttonStyle(.borderedProminent)

                if !model.settings.useMockBackend {
                    Label("真实接口已启用", systemImage: "bolt.horizontal.circle.fill")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(.green)
                } else {
                    Label("当前仍是模拟后端", systemImage: "exclamationmark.triangle.fill")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(.orange)
                }
            }
        }
        .padding(20)
        .frame(maxWidth: .infinity, alignment: .leading)
        .studyGlassCard()
    }

    private var selfCheckPanel: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("自检")
                    .font(.headline)
                Spacer()
                Button("运行自检") {
                    Task {
                        await model.runSelfCheck()
                    }
                }
                .buttonStyle(.borderedProminent)
            }

            Text("自检使用源码内置的细胞生物学课件文本和 ASR 文本，不依赖外部文件。")
                .foregroundStyle(.secondary)

            if let report = model.selfCheckReport {
                Text(report.summaryLine)
                    .font(.subheadline.weight(.semibold))
                ForEach(report.items) { item in
                    HStack(alignment: .top, spacing: 10) {
                        Text(item.outcome == .passed ? "PASS" : "FAIL")
                            .font(.caption.bold())
                            .foregroundStyle(item.outcome == .passed ? .green : .red)
                        VStack(alignment: .leading, spacing: 4) {
                            Text(item.title)
                                .font(.subheadline.weight(.semibold))
                            Text(item.detail)
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
            } else {
                Text("目前还没有自检结果。")
                    .foregroundStyle(.secondary)
            }
        }
        .padding(20)
        .frame(maxWidth: .infinity, alignment: .leading)
        .studyGlassCard()
    }

    private func timeLine(for instance: CourseInstance) -> String {
        let formatter = DateFormatter()
        formatter.timeZone = TimeZone(identifier: "Asia/Shanghai")
        formatter.dateFormat = "yyyy-MM-dd HH:mm"
        return "\(formatter.string(from: instance.startAt)) - \(formatter.string(from: instance.endAt))"
    }

    private var allowedCoursewareTypes: [UTType] {
        var values: [UTType] = [.pdf]
        if let pptx = UTType(filenameExtension: "pptx") {
            values.append(pptx)
        }
        return values
    }

    private var dashboardBackground: some View {
        LinearGradient(
            colors: [
                Color(red: 0.08, green: 0.10, blue: 0.15),
                Color(red: 0.04, green: 0.05, blue: 0.08)
            ],
            startPoint: .topLeading,
            endPoint: .bottomTrailing
        )
        .overlay(alignment: .topLeading) {
            Circle()
                .fill(Color.cyan.opacity(0.20))
                .frame(width: 320, height: 320)
                .blur(radius: 90)
                .offset(x: -40, y: -120)
        }
        .ignoresSafeArea()
    }
}

struct SessionView: View {
    @Bindable var model: StudyAppModel
    let session: ClassSession

    @State private var showImageImporter = false
    @State private var showCameraCapture = false
    @State private var showCompactSidebar = false
    @State private var selectedTurnID: String?
    @State private var selectedPhotoItem: PhotosPickerItem?
    @State private var showAttachmentActions = false

    private var currentSession: ClassSession {
        model.activeSession ?? session
    }

    private var displayedTurn: QATurn? {
        if let selectedTurnID,
           let matched = currentSession.qaTurns.first(where: { $0.id == selectedTurnID }) {
            return matched
        }
        return currentSession.qaTurns.last
    }

    var body: some View {
        ZStack {
            sessionBackground

            GeometryReader { proxy in
                let compact = proxy.size.width < 980

                Group {
                    if compact {
                        answerStage(compact: true)
                    } else {
                        HStack(alignment: .top, spacing: 18) {
                            sidebar
                                .frame(width: 320)
                            answerStage(compact: false)
                        }
                    }
                }
                .padding(.horizontal, 18)
                .padding(.top, 18)
                .padding(.bottom, 16)
            }
        }
        .safeAreaInset(edge: .bottom) {
            composerBar
                .padding(.horizontal, 18)
                .padding(.bottom, 14)
        }
        .sheet(isPresented: $showCameraCapture) {
            CameraCapturePicker { image in
                if let data = image.jpegData(compressionQuality: 0.94) {
                    model.attachQuestionImage(data: data, mimeType: "image/jpeg", displayName: "Camera Capture")
                } else {
                    model.statusMessage = "Camera capture failed to encode JPEG."
                }
            }
        }
        .sheet(isPresented: $showCompactSidebar) {
            compactSidebarSheet
        }
        .sheet(isPresented: $showImageImporter) {
            ImageDocumentPicker { url in
                model.attachQuestionImage(from: url)
            }
        }
        .onAppear {
            syncSelectedTurn()
        }
        .onChange(of: currentSession.qaTurns.map(\.id)) {
            syncSelectedTurn()
        }
        .onChange(of: selectedPhotoItem) { _, newItem in
            guard let newItem else { return }
            Task {
                await importPickedPhoto(from: newItem)
            }
        }
        .studyPencilControls(model: model, turnID: displayedTurn?.id)
    }

    private var sidebar: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                headerPanel
                modelPanel
                materialPanel
                historyPanel
                playbackPanel
            }
        }
    }

    private func answerStage(compact: Bool) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            stageTopBar(compact: compact)
            answerCanvas
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private var headerPanel: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(currentSession.instance.courseName)
                .font(.system(size: 28, weight: .bold, design: .rounded))
                .lineLimit(2)

            if let nextCourse = model.nextCourse {
                VStack(alignment: .leading, spacing: 4) {
                    Text("下节课")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                    Text(nextCourse.courseName)
                        .font(.subheadline.weight(.semibold))
                    Text(compactTimeLine(for: nextCourse))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            HStack(spacing: 8) {
                statusChip(
                    title: model.isRecordingClassAudio ? "录音中" : "已暂停",
                    systemImage: model.isRecordingClassAudio ? "waveform.circle.fill" : "pause.circle.fill",
                    tint: model.isRecordingClassAudio ? .red : .orange
                )
                statusChip(
                    title: model.settings.useMockBackend ? "模拟后端" : "真实接口",
                    systemImage: model.settings.useMockBackend ? "flask.fill" : "bolt.horizontal.circle.fill",
                    tint: model.settings.useMockBackend ? .orange : .green
                )
            }
        }
        .padding(18)
        .studyGlassCard()
    }

    private var modelPanel: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("课堂控制")
                .font(.headline)

            Picker("Question model", selection: binding(\.selectedQuestionModel)) {
                ForEach(QuestionModelChoice.allCases) { option in
                    Text(option.rawValue).tag(option)
                }
            }
            .pickerStyle(.segmented)

            Text(model.statusMessage)
                .font(.footnote)
                .foregroundStyle(.secondary)
                .lineLimit(3)

            HStack(spacing: 10) {
                Button(model.isRecordingClassAudio ? "暂停录音" : "继续录音") {
                    if model.isRecordingClassAudio {
                        model.pauseClassRecording()
                    } else {
                        model.resumeClassRecording()
                    }
                }
                .buttonStyle(.borderedProminent)

                Button("重跑 ASR") {
                    Task {
                        await model.retryQueuedASR()
                    }
                }
                .buttonStyle(.bordered)
            }

            HStack(spacing: 10) {
                Button("导出日志") {
                    model.prepareDiagnosticLogExport()
                }
                .buttonStyle(.bordered)

                if let exportedLogURL = model.exportedLogURL {
                    ShareLink(item: exportedLogURL) {
                        Label("分享日志", systemImage: "square.and.arrow.up")
                            .font(.footnote.weight(.semibold))
                    }
                    .buttonStyle(.borderedProminent)
                }
            }

            HStack(spacing: 10) {
                Button("导出 ASR 文本") {
                    model.prepareASRTextExport()
                }
                .buttonStyle(.bordered)

                if let exportedASRTextURL = model.exportedASRTextURL {
                    ShareLink(item: exportedASRTextURL) {
                        Label("分享 ASR 文本", systemImage: "doc.text")
                            .font(.footnote.weight(.semibold))
                    }
                    .buttonStyle(.borderedProminent)
                }
            }

            HStack(spacing: 10) {
                Button("导出录音") {
                    model.prepareRecordingExport()
                }
                .buttonStyle(.bordered)

                if let exportedRecordingsZipURL = model.exportedRecordingsZipURL {
                    ShareLink(item: exportedRecordingsZipURL) {
                        Label("分享录音 ZIP", systemImage: "waveform")
                            .font(.footnote.weight(.semibold))
                    }
                    .buttonStyle(.borderedProminent)
                }
            }

            Text("当前日志条数：\(model.diagnosticLogs.count)")
                .font(.caption)
                .foregroundStyle(.secondary)

            Button("结束上课", role: .destructive) {
                model.endClass()
            }
            .buttonStyle(.bordered)
        }
        .padding(18)
        .studyGlassCard()
    }

    private var materialPanel: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("持久上文")
                .font(.headline)

            HStack(spacing: 8) {
                statusChip(title: "\(currentSession.courseware.count) 份课件", systemImage: "doc.text.image", tint: .cyan)
                statusChip(title: "\(uploadedSegmentCount) 段 ASR", systemImage: "waveform.badge.mic", tint: .indigo)
            }

            if currentSession.courseware.isEmpty {
                Text("当前课堂没有预载课件。")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            } else {
                ForEach(currentSession.courseware.prefix(4)) { item in
                    VStack(alignment: .leading, spacing: 4) {
                        Text(item.url.lastPathComponent)
                            .font(.subheadline.weight(.semibold))
                            .lineLimit(1)
                        Text(item.kind.rawValue.uppercased())
                            .font(.caption.monospaced())
                            .foregroundStyle(.secondary)
                    }
                }
            }

            if let imageDataURL = model.stagedQuestionImageDataURL, !imageDataURL.isEmpty {
                Label("当前问题已附图", systemImage: "photo.badge.plus")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.yellow)
            }
        }
        .padding(18)
        .studyGlassCard()
    }

    private var historyPanel: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("问答")
                    .font(.headline)
                Spacer()
                Text("\(currentSession.qaTurns.count)")
                    .font(.caption.weight(.bold))
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(Color.white.opacity(0.08), in: Capsule())
            }

            if currentSession.qaTurns.isEmpty {
                Text("还没有提问。回答会直接显示在右侧主画布。")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            } else {
                ScrollView {
                    VStack(spacing: 10) {
                        ForEach(Array(currentSession.qaTurns.reversed())) { turn in
                            Button {
                                selectedTurnID = turn.id
                            } label: {
                                VStack(alignment: .leading, spacing: 6) {
                                    HStack {
                                        Text(turn.id)
                                            .font(.caption.monospaced().weight(.bold))
                                        statusBadge(for: turn.status)
                                        Spacer()
                                        if selectedTurnID == turn.id || (selectedTurnID == nil && turn.id == currentSession.qaTurns.last?.id) {
                                            Image(systemName: "arrow.right.circle.fill")
                                                .foregroundStyle(.cyan)
                                        }
                                    }
                                    Text(turn.question)
                                        .font(.subheadline.weight(.semibold))
                                        .lineLimit(2)
                                        .multilineTextAlignment(.leading)
                                    if !turn.referenceIDs.isEmpty {
                                        Text(turn.referenceIDs.joined(separator: ", "))
                                            .font(.caption.monospaced())
                                            .foregroundStyle(.secondary)
                                    }
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(14)
                                .background(
                                    RoundedRectangle(cornerRadius: 20, style: .continuous)
                                        .fill(Color.white.opacity(selectedTurnID == turn.id ? 0.12 : 0.05))
                                )
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
                .frame(maxHeight: 240)
            }
        }
        .padding(18)
        .studyGlassCard()
    }

    private var playbackPanel: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("最近回答音频")
                .font(.headline)

            if let latestAudio = currentSession.latestAnswerAudioFileName {
                Text(latestAudio)
                    .font(.caption.monospaced())
                    .foregroundStyle(.secondary)
                    .lineLimit(2)

                HStack(spacing: 10) {
                    Button(model.latestAnswerIsPlaying ? "播放中" : "播放") {
                        model.playAnswerAudio(turnID: displayedTurn?.id)
                    }
                    .buttonStyle(.borderedProminent)

                    Button("暂停") {
                        model.pauseLatestAnswerAudio()
                    }
                    .buttonStyle(.bordered)

                    Button("后退 15 秒") {
                        model.rewindLatestAnswerAudioBy15Seconds()
                    }
                    .buttonStyle(.bordered)
                }
            } else {
                Text("先得到一个回答，再生成 TTS。")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(18)
        .studyGlassCard()
    }

    private func stageTopBar(compact: Bool) -> some View {
        HStack(spacing: 10) {
            if compact {
                Button {
                    showCompactSidebar = true
                } label: {
                    Image(systemName: "sidebar.left")
                        .font(.system(size: 17, weight: .semibold))
                        .frame(width: 42, height: 42)
                }
                .buttonStyle(.bordered)
            }

            statusChip(title: currentSession.selectedQuestionModel.rawValue, systemImage: "sparkles", tint: .teal)
            Spacer()
            Button {
                Task {
                    await model.synthesizeAnswer(turnID: displayedTurn?.id)
                }
            } label: {
                if model.isSynthesizingTTS, model.synthesizingTTSTurnID == displayedTurn?.id {
                    HStack(spacing: 8) {
                        ProgressView()
                            .tint(.white)
                        Text("生成中...")
                    }
                } else {
                    Text("生成 TTS")
                }
            }
            .buttonStyle(.bordered)
            .disabled(displayedTurn == nil || model.isSynthesizingTTS)
        }
    }

    private var answerCanvas: some View {
        VStack(alignment: .leading, spacing: 18) {
            if let turn = displayedTurn {
                ScrollView {
                    VStack(alignment: .leading, spacing: 18) {
                        HStack(alignment: .top) {
                            VStack(alignment: .leading, spacing: 6) {
                                Text(turn.id)
                                    .font(.caption.monospaced().weight(.bold))
                                    .foregroundStyle(.secondary)
                                Text(turn.question)
                                    .font(.system(size: 30, weight: .bold, design: .rounded))
                                    .lineSpacing(2)
                            }
                            Spacer()
                            statusBadge(for: turn.status)
                            if turn.attachedImageDataURL != nil {
                                statusChip(title: "附图", systemImage: "photo", tint: .yellow)
                            }
                        }

                        if !turn.referenceIDs.isEmpty {
                            VStack(alignment: .leading, spacing: 6) {
                                Text("显式引用上文")
                                    .font(.headline)
                                Text(turn.referenceIDs.joined(separator: ", "))
                                    .font(.callout.monospaced())
                                    .foregroundStyle(.secondary)
                            }
                        }

                        Divider().opacity(0.18)

                        if turn.status == .pending {
                            HStack(spacing: 12) {
                                ProgressView()
                                    .tint(.cyan)
                                Text(turn.answer)
                                    .font(.system(size: 20, weight: .regular, design: .rounded))
                                    .foregroundStyle(.secondary)
                            }
                        } else {
                            Text(turn.answer)
                                .font(.system(size: 20, weight: .regular, design: .rounded))
                                .lineSpacing(8)
                                .foregroundStyle(turn.status == .failed ? .red : .primary)
                                .textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }

                        if model.isSynthesizingTTS, model.synthesizingTTSTurnID == turn.id {
                            HStack(spacing: 10) {
                                ProgressView()
                                    .tint(.cyan)
                                Text("正在生成这条回答的 TTS…")
                                    .font(.footnote)
                                    .foregroundStyle(.secondary)
                            }
                        } else if let fileName = turn.ttsAudioFileName, turn.status == .answered {
                            Label(fileName, systemImage: "waveform")
                                .font(.footnote.monospaced())
                                .foregroundStyle(.secondary)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            } else {
                emptyAnswerState
            }
        }
        .padding(28)
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .studyGlassCard()
    }

    private var compactSidebarSheet: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    headerPanel
                    modelPanel
                    materialPanel
                    historyPanel
                    playbackPanel
                }
                .padding(18)
            }
            .background(sessionBackground)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Text("课堂状态")
                        .font(.headline)
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("关闭") {
                        showCompactSidebar = false
                    }
                }
            }
        }
        .preferredColorScheme(.dark)
    }

    private var emptyAnswerState: some View {
        VStack(alignment: .leading, spacing: 18) {
            Text("直接开始提问")
                .font(.system(size: 34, weight: .bold, design: .rounded))
            Text("主画布会显示当前回答。持久上文只包括课件和已上传 ASR；如果要引用旧问题，请在输入框里写 `@Q-0001`。")
                .font(.body)
                .foregroundStyle(.secondary)

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 10) {
                    suggestionChip("概括本节课的主线")
                    suggestionChip("微管和中间丝有什么区别")
                    suggestionChip("@Q-0001 延续刚才的问题")
                }
            }

            if model.isSubmittingQuestion {
                ProgressView("正在发送问题…")
                    .tint(.cyan)
            }

            Spacer(minLength: 0)
        }
    }

    private var composerBar: some View {
        HStack(alignment: .bottom, spacing: 12) {
            HStack(spacing: 8) {
                if showAttachmentActions {
                    Button {
                        showCameraCapture = true
                        showAttachmentActions = false
                    } label: {
                        Image(systemName: "camera")
                            .font(.system(size: 16, weight: .semibold))
                            .frame(width: 38, height: 38)
                    }
                    .buttonStyle(.bordered)
                    .disabled(!UIImagePickerController.isSourceTypeAvailable(.camera))

                    PhotosPicker(selection: $selectedPhotoItem, matching: .images) {
                        Image(systemName: "photo.on.rectangle")
                            .font(.system(size: 16, weight: .semibold))
                            .frame(width: 38, height: 38)
                    }
                    .buttonStyle(.bordered)

                    Button {
                        showImageImporter = true
                        showAttachmentActions = false
                    } label: {
                        Image(systemName: "folder")
                            .font(.system(size: 16, weight: .semibold))
                            .frame(width: 38, height: 38)
                    }
                    .buttonStyle(.bordered)
                }

                Button {
                    withAnimation(.spring(response: 0.28, dampingFraction: 0.84)) {
                        showAttachmentActions.toggle()
                    }
                } label: {
                    Image(systemName: showAttachmentActions ? "xmark" : "plus")
                        .font(.system(size: 17, weight: .bold))
                        .frame(width: 40, height: 40)
                }
                .buttonStyle(.bordered)
            }

            VStack(alignment: .leading, spacing: 8) {
                TextField("@Q-0001 这里输入问题", text: binding(\.pendingQuestion), axis: .vertical)
                    .textFieldStyle(.plain)
                    .lineLimit(1...6)

                HStack(spacing: 10) {
                    Text("默认不把本次问题写回上文")
                        .font(.caption)
                        .foregroundStyle(.secondary)

                    if model.stagedQuestionImageDataURL != nil {
                        Button {
                            model.clearAttachedQuestionImage()
                        } label: {
                            Label("已附图", systemImage: "photo.fill")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.yellow)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            Button {
                Task {
                    await model.askCurrentQuestion()
                }
            } label: {
                if model.isSubmittingQuestion {
                    ProgressView()
                        .tint(.white)
                        .frame(width: 44, height: 44)
                } else {
                    Image(systemName: "arrow.up")
                        .font(.system(size: 18, weight: .bold))
                        .frame(width: 44, height: 44)
                }
            }
            .buttonStyle(.borderedProminent)
            .disabled(model.isSubmittingQuestion)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 28, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 28, style: .continuous)
                .stroke(Color.white.opacity(0.08), lineWidth: 1)
        )
        .studyGlassCard()
    }

    private var sessionBackground: some View {
        LinearGradient(
            colors: [
                Color(red: 0.03, green: 0.05, blue: 0.08),
                Color(red: 0.05, green: 0.09, blue: 0.13),
                Color(red: 0.01, green: 0.02, blue: 0.04)
            ],
            startPoint: .topLeading,
            endPoint: .bottomTrailing
        )
        .overlay(alignment: .topTrailing) {
            Circle()
                .fill(Color.cyan.opacity(0.16))
                .frame(width: 360, height: 360)
                .blur(radius: 120)
                .offset(x: 120, y: -120)
        }
        .overlay(alignment: .bottomLeading) {
            Circle()
                .fill(Color.teal.opacity(0.12))
                .frame(width: 420, height: 420)
                .blur(radius: 140)
                .offset(x: -120, y: 120)
        }
        .ignoresSafeArea()
    }

    private var uploadedSegmentCount: Int {
        currentSession.asrSegments.filter { !$0.transcriptText.isEmpty }.count
    }

    private func binding<Value>(_ keyPath: WritableKeyPath<ClassSession, Value>) -> Binding<Value> {
        Binding(
            get: { model.activeSession?[keyPath: keyPath] ?? session[keyPath: keyPath] },
            set: { newValue in
                guard var current = model.activeSession else { return }
                current[keyPath: keyPath] = newValue
                model.activeSession = current
            }
        )
    }

    private func compactTimeLine(for instance: CourseInstance) -> String {
        let formatter = DateFormatter()
        formatter.timeZone = TimeZone(identifier: "Asia/Shanghai")
        formatter.dateFormat = "MM-dd HH:mm"
        return formatter.string(from: instance.startAt)
    }

    private func syncSelectedTurn() {
        guard let latestTurn = currentSession.qaTurns.last else {
            selectedTurnID = nil
            return
        }

        if latestTurn.status == .pending {
            selectedTurnID = latestTurn.id
            return
        }

        if let selectedTurnID,
           currentSession.qaTurns.contains(where: { $0.id == selectedTurnID }) {
            return
        }

        selectedTurnID = latestTurn.id
    }

    private func statusChip(title: String, systemImage: String, tint: Color) -> some View {
        Label(title, systemImage: systemImage)
            .font(.caption.weight(.semibold))
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .background(tint.opacity(0.16), in: Capsule())
            .overlay(
                Capsule()
                    .stroke(tint.opacity(0.32), lineWidth: 1)
            )
    }

    private func suggestionChip(_ text: String) -> some View {
        Text(text)
            .font(.footnote.weight(.medium))
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .background(Color.white.opacity(0.05), in: Capsule())
    }

    private func importPickedPhoto(from item: PhotosPickerItem) async {
        do {
            guard let data = try await item.loadTransferable(type: Data.self) else {
                model.statusMessage = "Photo picker returned no data."
                return
            }
            let mimeType = item.supportedContentTypes.first?.preferredMIMEType ?? "image/jpeg"
            model.attachQuestionImage(data: data, mimeType: mimeType, displayName: "Photo Library")
            selectedPhotoItem = nil
        } catch {
            model.statusMessage = "Photo picker failed: \(error.localizedDescription)"
        }
    }

    private func statusBadge(for status: QATurn.DeliveryStatus) -> some View {
        let title: String
        let tint: Color

        switch status {
        case .pending:
            title = "发送中"
            tint = .orange
        case .answered:
            title = "已完成"
            tint = .green
        case .failed:
            title = "失败"
            tint = .red
        }

        return Text(title)
            .font(.caption2.weight(.bold))
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .background(tint.opacity(0.18), in: Capsule())
            .overlay(
                Capsule()
                    .stroke(tint.opacity(0.32), lineWidth: 1)
            )
            .foregroundStyle(tint)
    }
}

private struct CameraCapturePicker: UIViewControllerRepresentable {
    let onImagePicked: (UIImage) -> Void
    @Environment(\.dismiss) private var dismiss

    func makeUIViewController(context: Context) -> UIImagePickerController {
        let picker = UIImagePickerController()
        picker.sourceType = .camera
        picker.cameraCaptureMode = .photo
        picker.delegate = context.coordinator
        return picker
    }

    func updateUIViewController(_ uiViewController: UIImagePickerController, context: Context) {
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(onImagePicked: onImagePicked, dismiss: dismiss)
    }

    final class Coordinator: NSObject, UINavigationControllerDelegate, UIImagePickerControllerDelegate {
        let onImagePicked: (UIImage) -> Void
        let dismiss: DismissAction

        init(onImagePicked: @escaping (UIImage) -> Void, dismiss: DismissAction) {
            self.onImagePicked = onImagePicked
            self.dismiss = dismiss
        }

        func imagePickerControllerDidCancel(_ picker: UIImagePickerController) {
            dismiss()
        }

        func imagePickerController(
            _ picker: UIImagePickerController,
            didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey: Any]
        ) {
            if let image = info[.originalImage] as? UIImage {
                onImagePicked(image)
            }
            dismiss()
        }
    }
}

private struct ImageDocumentPicker: UIViewControllerRepresentable {
    let onPick: (URL) -> Void
    @Environment(\.dismiss) private var dismiss

    func makeUIViewController(context: Context) -> UIDocumentPickerViewController {
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: [.image], asCopy: false)
        picker.allowsMultipleSelection = false
        picker.delegate = context.coordinator
        return picker
    }

    func updateUIViewController(_ uiViewController: UIDocumentPickerViewController, context: Context) {
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(onPick: onPick, dismiss: dismiss)
    }

    final class Coordinator: NSObject, UIDocumentPickerDelegate {
        let onPick: (URL) -> Void
        let dismiss: DismissAction

        init(onPick: @escaping (URL) -> Void, dismiss: DismissAction) {
            self.onPick = onPick
            self.dismiss = dismiss
        }

        func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
            dismiss()
        }

        func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
            if let url = urls.first {
                onPick(url)
            }
            dismiss()
        }
    }
}

struct SettingsView: View {
    @Binding var settings: AppSettings
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                TextField("DashScope API Key", text: $settings.apiKey)
                TextField("Base URL", text: $settings.baseURL)
                TextField("ASR model", text: $settings.asrModel)
                TextField("TTS model", text: $settings.ttsModel)
                TextField("TTS voice", text: $settings.ttsVoice)
                TextField("TTS language type", text: $settings.ttsLanguageType)
                Toggle("Use mock backend", isOn: $settings.useMockBackend)
            }
            .navigationTitle("Settings")
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Done") {
                        dismiss()
                    }
                }
            }
        }
    }
}

private struct StudyGlassCardModifier: ViewModifier {
    func body(content: Content) -> some View {
        if #available(iOS 26, *) {
            content
                .background(.clear)
                .glassEffect(.regular.interactive(), in: .rect(cornerRadius: 28))
        } else {
            content
                .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 28, style: .continuous))
        }
    }
}

private extension View {
    func studyGlassCard() -> some View {
        modifier(StudyGlassCardModifier())
    }
}

private struct StudyPencilControlsModifier: ViewModifier {
    let model: StudyAppModel
    let turnID: String?

    @ViewBuilder
    func body(content: Content) -> some View {
        if #available(iOS 26, *) {
            content
                .onPencilSqueeze { phase in
                    if case .ended = phase {
                        Task {
                            await model.handlePencilSqueeze(turnID: turnID)
                        }
                    }
                }
                .onPencilDoubleTap { _ in
                    Task {
                        await model.handlePencilDoubleTap(turnID: turnID)
                    }
                }
        } else {
            content
        }
    }
}

private extension View {
    func studyPencilControls(model: StudyAppModel, turnID: String?) -> some View {
        modifier(StudyPencilControlsModifier(model: model, turnID: turnID))
    }
}
