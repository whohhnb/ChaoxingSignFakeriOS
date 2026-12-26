import AVFoundation
import CoreLocation
import PhotosUI
import SwiftUI
import Observation

private enum QRCodeLocationSource: Equatable {
    case saved
    case target
    case current
}

struct QRCodeSignView: View {
    let destination: SignDestination?

    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @State private var flow: SignFlowModel?
    @State private var activeDestination: SignDestination?
    @State private var payload: QRCodePayload?
    @State private var coordinator = QRScanCoordinator()
    @State private var isPreparing = false
    @State private var qrExpired = false
    @State private var showAccountSheet = false
    @State private var showFaceSheet = false
    @StateObject private var locationService = LocationService()
    @State private var errorMessage: String?
    @State private var isLiveScanning = false
    @State private var liveFeed = QRPayloadFeed()
    @State private var liveError: String?
    @State private var preflightStatus: SignActivityStatus?
    @State private var preflightAttendance: AttendanceStatus = .unknown
    @State private var preflightLoading = false
    @State private var preflightDone = false
    @State private var preflightFailed = false
    @State private var preflightEnded: Bool?
    @State private var preflightSignOut: SignOutInfo?
    @State private var pendingContinuous = false
    @State private var pendingForOthers = false
    @State private var waitingForContinuousCode = false
    @State private var currentAlreadySigned = false
    @State private var showManualInput = false
    @State private var scannerController = QRScannerController()
    @State private var showPhotoPicker = false
    @State private var pickerItem: PhotosPickerItem?
    @State private var isRecognizingImage = false
    @State private var pendingCodes: [String] = []
    @State private var showCodeSelection = false
    @State private var photoError: String?
    @State private var awaitingContinuousStart = false
    @State private var cameraRetryToken = UUID()
    @State private var preparationTask: Task<Void, Never>?
    @State private var freshScanTask: Task<Void, Never>?
    @State private var pendingContinuousAfterFace = false
    @State private var preselectedAccountIDs: Set<String> = []
    @State private var hasInitializedPreselection = false
    @State private var qrLocationSource: QRCodeLocationSource?
    @State private var qrSavedLocation: StoredLocation?

    private var actionName: String {
        (activeDestination ?? destination)?.actionName ?? "签到"
    }

    private var isSignOutContext: Bool {
        (activeDestination ?? destination)?.isSignOut == true
    }

    private var hasSelectableOtherAccounts: Bool {
        app.accountChoices().contains { !$0.isSelf && !$0.isObsolete }
    }

    private var selectionActionName: String {
        (activeDestination ?? destination)?.actionName ?? ""
    }

    private var preselectionAccounts: [AccountChoice] {
        if let flow {
            return flow.accounts
        }
        return app.accountChoices().filter { !pendingForOthers || !$0.isSelf }
    }

    private var preselectionTitle: String {
        selectionActionName.isEmpty ? "选择账号" : "选择\(selectionActionName)账号"
    }

    private var selectedPreselectionCount: Int {
        let selected = preselectedAccountIDs
        return preselectionAccounts.filter { !$0.isObsolete && selected.contains($0.id) }.count
    }

    private var selectablePreselectionCount: Int {
        preselectionAccounts.filter { !$0.isObsolete }.count
    }

    private var scannerAccountSelection: Binding<Set<String>>? {
        guard flow?.session?.rows.isEmpty != false,
              selectablePreselectionCount > 0 else { return nil }
        return $preselectedAccountIDs
    }

    private var isInputBusy: Bool {
        showManualInput || showPhotoPicker || isRecognizingImage || showCodeSelection
    }

    var body: some View {
        @Bindable var coordinator = coordinator

        return ScrollView {
            pageContent
            .padding(.horizontal, AppTheme.pagePadding)
            .readableWidth()
            .padding(.vertical, 14)
        }
        .background(Color.appPage)
        .safeAreaInset(edge: .bottom, spacing: 0) {
            pinnedPrimaryActionBar
        }
        .navigationTitle("二维码\(actionName)")
        .navigationBarTitleDisplayMode(.inline)
        .task {
            initializePreselectionIfNeeded()
            await runPreflight()
            flow?.ensureActivityRefresh()
            if let flow,
               flow.signInfo.intValue("ifopenAddress") == 1,
               qrLocationSource == .current {
                locationService.start()
            }
        }
        .task {
            while !Task.isCancelled {
                do {
                    try await Task.sleep(for: .seconds(30))
                } catch {
                    return
                }
                guard flow == nil,
                      preflightDone,
                      !preflightLoading,
                      !coordinator.isScanning,
                      !pendingForOthers,
                      !pendingContinuous,
                      !waitingForContinuousCode,
                      !isPreparing else { continue }
                await refreshPreflightStatus()
            }
        }
        .onDisappear {
            preparationTask?.cancel()
            freshScanTask?.cancel()
            flow?.stopRefreshing()
            locationService.stop()
            liveFeed.cancel()
            flow?.session?.qrPayloadProvider = nil
            flow?.session?.cancel()
            coordinator.cancelPending()
            isLiveScanning = false
            awaitingContinuousStart = false
        }
        .onChange(of: errorMessage) { _, message in
            if let message {
                AccessibilityAnnouncement.announce(message)
            }
        }
        .onChange(of: photoError) { _, message in
            if let message {
                AccessibilityAnnouncement.announce(message)
            }
        }
        .onChange(of: liveError) { _, message in
            if let message {
                AccessibilityAnnouncement.announce(message)
            }
        }
        .onChange(of: flow?.session?.finished) { _, finished in
            if finished == true {
                isLiveScanning = false
                liveFeed.cancel()
                flow?.session?.qrPayloadProvider = nil
                if flow?.session?.allSucceeded == true {
                    qrExpired = false
                    AccessibilityAnnouncement.announce("全部账号已完成\(actionName)")
                } else if flow?.session?.rows.contains(where: { $0.state == .failed }) == true {
                    AccessibilityAnnouncement.announce("批量\(actionName)已结束，部分账号失败")
                }
            }
        }
        .onChange(of: locationService.updateToken) { _, _ in
            guard let flow,
                  flow.signInfo.intValue("ifopenAddress") == 1,
                  qrLocationSource == .current,
                  isLocationAuthorized,
                  let coordinate = locationService.currentBD09 else { return }
            let address = locationService.currentAddress.isEmpty
                ? coordinateText(latitude: coordinate.latitude, longitude: coordinate.longitude)
                : locationService.currentAddress
            flow.location = SignLocation(
                latitude: coordinate.latitude,
                longitude: coordinate.longitude,
                address: address
            )
            if awaitingContinuousStart, !qrExpired, let destination = activeDestination {
                awaitingContinuousStart = false
                startContinuous(flow, destination: destination)
            }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active {
                if let flow {
                    Task { await flow.refreshActivityStatus() }
                } else if preflightDone {
                    Task { await refreshPreflightStatus() }
                }
                if qrLocationSource == .current {
                    locationService.start()
                }
            }
            guard phase == .active,
                  AVCaptureDevice.authorizationStatus(for: .video) == .authorized else { return }
            guard errorMessage == QRScannerNotice.cameraPermissionDenied
                || liveError == QRScannerNotice.cameraPermissionDenied else { return }
            errorMessage = nil
            liveError = nil
            cameraRetryToken = UUID()
        }
        .fullScreenCover(isPresented: $coordinator.isScanning, onDismiss: {
            coordinator.cancelPending()
            if payload == nil {
                pendingContinuous = false
                waitingForContinuousCode = false
            }
        }) {
            QRScannerScreen(
                onCode: handleScannedCode,
                onFailure: { message in
                    errorMessage = message
                },
                accounts: preselectionAccounts,
                selectedAccountIDs: scannerAccountSelection,
                accountActionName: selectionActionName
            )
        }
        .sheet(isPresented: $showAccountSheet) {
            if let flow {
                AccountSelectorSheet(
                    accounts: flow.accounts,
                    selection: selectionBinding(for: flow),
                    actionName: actionName,
                    isEditable: flow.session?.rows.isEmpty ?? true
                )
            }
        }
        .sheet(isPresented: $showFaceSheet, onDismiss: {
            pendingContinuousAfterFace = false
        }) {
            if let flow {
                FaceSelectionSheet(
                    accounts: flow.selectedAccounts,
                    actionName: actionName,
                    initialChoices: flow.faceChoices
                ) { choices in
                    flow.faceChoices.merge(choices) { _, new in new }
                    if pendingContinuousAfterFace, let destination = activeDestination {
                        pendingContinuousAfterFace = false
                        startContinuous(flow, destination: destination)
                    }
                }
            }
        }
        .sheet(isPresented: $showManualInput) {
            QRManualInputSheet { code in
                showManualInput = false
                handleManualContinuousCode(code)
            }
        }
        .qrImageImport(
            isPickerPresented: $showPhotoPicker,
            pickerItem: $pickerItem,
            isRecognizing: $isRecognizingImage,
            pendingCodes: $pendingCodes,
            isCodeSelectionPresented: $showCodeSelection,
            errorMessage: $photoError,
            onCode: { code in
                handleManualContinuousCode(code)
            }
        )
        .sheet(item: captchaBinding) { prompt in
            CaptchaSheet(prompt: prompt, actionName: actionName) { resolution in
                flow?.session?.resolveCaptcha(resolution)
            }
        }
        .task(id: payload?.code) {
            guard let code = payload?.code else { return }
            while !Task.isCancelled {
                if flow?.session?.allSucceeded == true {
                    qrExpired = false
                    return
                }
                if let current = payload,
                   current.code == code,
                   let signer = flow?.signer {
                    let expired = await signer.isQRCodeExpired(current)
                    guard !Task.isCancelled,
                          payload?.code == code,
                          flow?.session?.allSucceeded != true else { return }
                    if expired == true {
                        qrExpired = true
                        return
                    }
                }
                do {
                    try await Task.sleep(for: .seconds(3))
                } catch {
                    return
                }
            }
        }
    }

    private func runPreflight() async {
        guard !preflightDone else { return }
        preflightDone = true
        guard let destination else { return }
        preflightStatus = nil
        preflightAttendance = .unknown
        preflightFailed = false
        preflightSignOut = nil
        errorMessage = nil
        guard let client = app.client else {
            errorMessage = "登录已失效，请重新登录"
            preflightFailed = true
            return
        }
        preflightLoading = true
        do {
            let signer = ChaoxingSigner(client: client, destination: destination)
            let check = try await signer.preSign()
            let status = check.status
            let info = try await signer.getSignInfo()
            let currentEnded: Bool
            if let remoteStatus = info.int("status") {
                let endTime = info.int64("endtime") ?? info.int64("endTime")
                currentEnded = ActivityLifecycle.isEnded(status: remoteStatus, endTime: endTime)
            } else {
                currentEnded = destination.isEnded
            }
            preflightEnded = currentEnded
            var pageStatus: SignActivityStatus?
            if status == .alreadySigned {
                pageStatus = .alreadySigned
            } else if status == .expired || currentEnded {
                pageStatus = .expired
            } else {
                coordinator.isScanning = true
            }
            preflightAttendance = AttendanceStatus.resolve(
                official: check.attendance,
                signStatus: status,
                isEnded: currentEnded,
                isSignOut: destination.isSignOut
            )
            if let pageStatus {
                if !info.isEmpty {
                    preflightSignOut = SignFlowModel.signOutInfo(
                        from: info,
                        classId: destination.classId,
                        courseId: destination.courseId
                    )
                }
                preflightStatus = pageStatus
            }
            preflightLoading = false
            preflightFailed = false
        } catch {
            preflightLoading = false
            preflightFailed = true
            errorMessage = app.message(for: error, isSignOut: destination.isSignOut)
        }
    }

    private func refreshPreflightStatus() async {
        guard flow == nil,
              let destination,
              let client = app.client,
              !preflightLoading,
              !coordinator.isScanning,
              !pendingForOthers,
              !pendingContinuous,
              !waitingForContinuousCode,
              !isPreparing else { return }
        do {
            let wasFailed = preflightFailed
            let signer = ChaoxingSigner(client: client, destination: destination)
            let check = try await signer.preSignForDisplay()
            let info = try await signer.getSignInfo()
            let currentEnded: Bool
            if let remoteStatus = info.int("status") {
                let endTime = info.int64("endtime") ?? info.int64("endTime")
                currentEnded = ActivityLifecycle.isEnded(status: remoteStatus, endTime: endTime)
            } else {
                currentEnded = destination.isEnded
            }
            preflightEnded = currentEnded
            preflightAttendance = AttendanceStatus.resolve(
                official: check.attendance,
                signStatus: check.status,
                isEnded: currentEnded,
                isSignOut: destination.isSignOut
            )
            if check.status == .alreadySigned {
                preflightStatus = .alreadySigned
            } else if check.status == .expired || currentEnded {
                preflightStatus = .expired
            } else {
                preflightStatus = nil
            }
            if preflightStatus != nil, !info.isEmpty {
                preflightSignOut = SignFlowModel.signOutInfo(
                    from: info,
                    classId: destination.classId,
                    courseId: destination.courseId
                )
            } else {
                preflightSignOut = nil
            }
            preflightFailed = false
            preflightLoading = false
            if wasFailed {
                errorMessage = nil
            }
        } catch {
        }
    }

    private func retryPreflight() {
        preflightStatus = nil
        preflightAttendance = .unknown
        preflightEnded = nil
        preflightSignOut = nil
        preflightFailed = false
        preflightLoading = true
        errorMessage = nil
        preflightDone = false
        Task { await runPreflight() }
    }

    private var preflightFailureCard: some View {
        VStack(spacing: 10) {
            Text("检查\(actionName)状态失败")
                .font(.footnote.weight(.semibold))
            if let errorMessage, !errorMessage.isEmpty {
                Text(errorMessage)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }
            Button("重试", action: retryPreflight)
                .buttonStyle(SecondaryButtonStyle())
                .frame(maxWidth: 180)
            Button("返回", action: { dismiss() })
                .font(.footnote.weight(.semibold))
                .foregroundStyle(.secondary)
                .buttonStyle(PressableButtonStyle())
                .minimumHitTarget()
        }
        .card()
    }

    @ViewBuilder
    private var pinnedPrimaryActionBar: some View {
        if let flow,
           let destination = activeDestination,
           flow.status == .ready,
           !flow.isLoading,
           flow.errorMessage == nil,
           !preflightLoading,
           preflightStatus == nil,
           self.destination == nil || preflightDone {
            VStack(spacing: 0) {
                Divider()
                SignPrimaryAction(
                    title: primaryActionTitle(flow),
                    isEnabled: payload != nil
                        && !flow.selection.isEmpty
                        && !isLiveScanning
                        && !qrExpired
                        && (flow.signInfo.intValue("ifopenAddress") != 1 || flow.location != nil)
                        && flow.canContinueSigning,
                    isLoading: flow.session?.isSigning ?? false,
                    actionName: actionName
                ) {
                    if let session = flow.session, !session.rows.isEmpty, !session.allSucceeded {
                        session.resumeUnfinished()
                    } else {
                        start(flow, destination: destination)
                    }
                }
                .padding(.horizontal, AppTheme.pagePadding)
                .padding(.vertical, 10)
                .readableWidth()
            }
            .background(.bar)
        }
    }

    @ViewBuilder
    private var pageContent: some View {
        VStack(spacing: 16) {
            if let destination, flow == nil {
                SignScreenHeader(
                    destination: destination,
                    subtitle: "二维码\(actionName)",
                    isEnded: preflightEnded
                )
            }
            if preflightLoading {
                LoadingStateView(text: "正在检查\(actionName)状态").card()
            } else if let preflightStatus {
                VStack(spacing: 12) {
                    if let signOut = preflightSignOut {
                        SignOutBanner(info: signOut, onOpen: { activeId in
                            app.openRedirect(
                                activeId: activeId,
                                classId: signOut.classId,
                                courseId: signOut.courseId
                            )
                        })
                    }
                    SignNotReadyView(
                        status: preflightStatus,
                        onBack: { dismiss() },
                        onSignForOthers: hasSelectableOtherAccounts ? { enterPreflightForOthers() } : nil,
                        isSignOut: destination?.isSignOut == true,
                        attendance: preflightAttendance
                    ).card()
                }
            } else if destination != nil && !preflightDone {
                LoadingStateView(text: "正在检查\(actionName)状态").card()
            } else if preflightFailed && flow == nil {
                preflightFailureCard
            } else if let flow, let activeDestination {
                content(flow, destination: activeDestination)
            } else if isPreparing {
                LoadingStateView(text: "正在解析\(actionName)二维码").card()
            } else if waitingForContinuousCode {
                continuousWaitingCard
            } else {
                scanPromptCard
            }
        }
    }

    private func enterPreflightForOthers() {
        preflightStatus = nil
        pendingForOthers = true
        pendingContinuous = false
        waitingForContinuousCode = false
        errorMessage = nil
        hasInitializedPreselection = true
        preselectedAccountIDs = Set(
            app.accountChoices()
                .filter { !$0.isSelf && !$0.isObsolete }
                .map(\.id)
        )
    }

    private func initializePreselectionIfNeeded() {
        guard !hasInitializedPreselection else { return }
        hasInitializedPreselection = true
        preselectedAccountIDs = Set(
            app.accountChoices()
                .filter { !$0.isObsolete }
                .map(\.id)
        )
    }

    private func selectionBinding(for flow: SignFlowModel) -> Binding<Set<String>> {
        Binding(
            get: { flow.selection },
            set: { newValue in
                flow.selection = newValue
                preselectedAccountIDs = newValue
            }
        )
    }

    private var captchaBinding: Binding<CaptchaPrompt?> {
        Binding(
            get: { flow?.session?.captcha },
            set: { newValue in if newValue == nil { flow?.session?.resolveCaptcha(nil) } }
        )
    }

    private var scanPromptCard: some View {
        VStack(spacing: 14) {
            Image(systemName: "qrcode.viewfinder")
                .font(.system(size: 52, weight: .light))
                .foregroundStyle(Color.appPurple)
            if pendingForOthers {
                Label("将为其他账号\(actionName)", systemImage: "person.2.fill")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(Color.appTeal)
            }
            Text("扫描老师展示的\(actionName)二维码")
                .font(.system(.headline, design: .rounded))
            Text("普通扫码可在扫码页顶部选择账号，连续扫码模式可在下方列表选择账号；默认全选，可按需取消。扫描后按已选账号批量\(actionName)，需要定位的活动会先确认位置。")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            if let errorMessage {
                Text(errorMessage)
                    .font(.caption)
                    .foregroundStyle(Color.appDanger)
            }
            Button("普通扫码") {
                pendingContinuous = false
                waitingForContinuousCode = false
                errorMessage = nil
                coordinator.isScanning = true
            }
            .buttonStyle(PrimaryButtonStyle())
            Button("连续扫码模式") {
                pendingContinuous = true
                waitingForContinuousCode = true
                errorMessage = nil
            }
            .buttonStyle(SecondaryButtonStyle())
        }
        .padding(24)
        .card()
    }

    private var continuousWaitingCard: some View {
        VStack(spacing: 12) {
            Label("连续扫码模式", systemImage: "qrcode.viewfinder")
                .font(.system(.headline, design: .rounded))
            if pendingForOthers {
                Label("将为其他账号\(actionName)", systemImage: "person.2.fill")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(Color.appTeal)
            }
            Text("选择要\(actionName)的账号，扫描第一张有效二维码后会为已选账号开始批量\(actionName)，并保持取景直到退出或活动结束；需要定位的活动会先确认位置。")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            QRScannerView(
                isContinuous: true,
                controller: scannerController,
                onCode: { code in
                    guard !isInputBusy else { return }
                    handleScannedCode(code)
                },
                onFailure: { message in errorMessage = message }
            )
            .id(cameraRetryToken)
            .frame(height: 260)
            .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
            QRScannerControlsBar(controls: scannerController)
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text(preselectionTitle)
                        .font(.subheadline.weight(.semibold))
                    Spacer()
                    Text("已选 \(selectedPreselectionCount)/\(selectablePreselectionCount)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                ScrollView {
                    SignAccountList(
                        accounts: preselectionAccounts,
                        selection: $preselectedAccountIDs,
                        showsCard: false
                    )
                }
                .frame(maxHeight: 200)
                .scrollIndicators(.visible)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if isRecognizingImage {
                HStack(spacing: 8) {
                    ProgressView()
                    Text("正在识别图片中的二维码")
                        .font(.caption)
                }
            }
            HStack(spacing: 10) {
                Button("相册识别") {
                    photoError = nil
                    showPhotoPicker = true
                }
                .buttonStyle(SecondaryButtonStyle())
                .disabled(isRecognizingImage || showCodeSelection)
                Button("手动输入二维码") {
                    showManualInput = true
                }
                .buttonStyle(SecondaryButtonStyle())
                .disabled(isRecognizingImage || showCodeSelection)
            }
            if let errorMessage {
                Text(errorMessage)
                    .font(.caption)
                    .foregroundStyle(Color.appDanger)
                    .multilineTextAlignment(.center)
            }
            if errorMessage == QRScannerNotice.cameraPermissionDenied {
                SystemSettingsButton()
            }
            if let photoError {
                Text(photoError)
                    .font(.caption)
                    .foregroundStyle(Color.appDanger)
                    .multilineTextAlignment(.center)
            }
            Button("取消连续扫码") {
                waitingForContinuousCode = false
                pendingContinuous = false
            }
            .buttonStyle(SecondaryButtonStyle())
        }
        .padding(.vertical, 12)
        .card(padding: 12)
    }

    @ViewBuilder
    private func content(_ flow: SignFlowModel, destination: SignDestination) -> some View {
        SignScreenHeader(destination: destination, subtitle: "二维码\(actionName)")
        if let signOut = flow.signOut {
            SignOutBanner(info: signOut, onOpen: { flow.openRedirect(activeId: $0) })
        }
        if let errorMessage, errorMessage != flow.errorMessage {
            Text(errorMessage)
                .font(.footnote)
                .foregroundStyle(Color.appDanger)
                .multilineTextAlignment(.center)
                .frame(maxWidth: .infinity)
                .card()
        }
        if isLiveScanning {
            liveScannerCard
        }
        if qrExpired && !isLiveScanning {
            expiredBanner
        }
        if flow.isLoading {
            LoadingStateView(text: "正在\(actionName)预检").card()
        } else if let error = flow.errorMessage {
            VStack(spacing: 10) {
                Text(error)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                Button("重新加载") { Task { await flow.load() } }
                    .buttonStyle(SecondaryButtonStyle())
                    .frame(maxWidth: 180)
            }
            .card()
        } else if flow.status != .ready {
            SignNotReadyView(
                status: flow.status,
                onBack: { dismiss() },
                onSignForOthers: flow.hasSelectableOtherAccounts ? {
                    flow.allowSignForOthers()
                    flow.applySelection(preselectedAccountIDs)
                    preselectedAccountIDs = flow.selection
                    if let destination = activeDestination {
                        beginSigningIfPossible(flow, destination: destination)
                    }
                } : nil,
                isSignOut: destination.isSignOut,
                attendance: flow.attendance
            ).card()
        } else {
            if currentAlreadySigned {
                Label(
                    currentSignedMessage(flow),
                    systemImage: "info.circle"
                )
                .font(.caption)
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
            }

            HStack(spacing: 10) {
                IconBadge(icon: "checkmark.seal.fill", color: .appSuccess)
                VStack(alignment: .leading, spacing: 2) {
                    Text("二维码已读取")
                        .font(.subheadline.weight(.semibold))
                    Text(payload?.isStatic == true ? "静态二维码" : "动态二维码")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button("重新扫描") { openFreshScanner() }
                    .font(.footnote.weight(.semibold))
                    .buttonStyle(PressableButtonStyle())
                    .minimumHitTarget()
                    .disabled(flow.session?.isSigning == true || isLiveScanning || !flow.canContinueSigning)
            }
            .card(padding: 12)

            if flow.signInfo.intValue("ifopenAddress") == 1 {
                qrLocationCard(flow)
            }

            SignAccountsSection(
                accounts: flow.accounts,
                selection: selectionBinding(for: flow),
                showSheet: $showAccountSheet,
                actionName: actionName,
                isEditable: flow.session?.rows.isEmpty ?? true
            )

            FaceSummaryCard(
                isRequired: flow.isFaceRequired,
                accounts: flow.selectedAccounts,
                choices: flow.faceChoices,
                onTap: { showFaceSheet = true }
            )

            SignProgressView(
                rows: flow.session?.rows ?? [],
                isSigning: flow.session?.isSigning ?? false,
                onRetry: { id in flow.session?.retry(accountID: id) }
            )

            if payload?.isStatic == false, !isLiveScanning, flow.canContinueSigning {
                Button("连续\(actionName)（保持取景）") {
                    startContinuous(flow, destination: destination)
                }
                .buttonStyle(SecondaryButtonStyle())
                .disabled(flow.session?.isSigning == true || flow.selection.isEmpty || qrExpired)
            }

            if isLiveScanning {
                Button("停止连续\(actionName)") {
                    stopContinuous(flow)
                }
                .buttonStyle(SecondaryButtonStyle())
            }

            if flow.session?.rows.isEmpty == false, !flow.canContinueSigning {
                Button("扫描新的二维码") { resetForNewQRCode() }
                    .buttonStyle(SecondaryButtonStyle())
            }
        }
    }

    private func qrLocationCard(_ flow: SignFlowModel) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                IconBadge(icon: "location.fill", color: .appTeal)
                VStack(alignment: .leading, spacing: 2) {
                    Text(qrLocationTitle)
                        .font(.subheadline.weight(.semibold))
                    Text(qrLocationAddress(flow))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
                Spacer(minLength: 0)
                Menu {
                    if qrSavedLocation != nil {
                        Button("使用上次位置") {
                            selectQRCodeLocation(.saved, flow: flow)
                        }
                    }
                    if let target = flow.locationDetail, target.isAvailable {
                        Button("使用活动目标点") {
                            selectQRCodeLocation(.target, flow: flow)
                        }
                    }
                    Button("使用当前位置") {
                        selectQRCodeLocation(.current, flow: flow)
                    }
                } label: {
                    Label("切换", systemImage: "arrow.triangle.2.circlepath")
                        .font(.footnote.weight(.semibold))
                        .minimumHitTarget()
                }
                .disabled(flow.session?.rows.isEmpty == false || flow.session?.isSigning == true || isLiveScanning)
            }
            if qrLocationSource == .current,
               locationService.authorizationStatus == .denied || locationService.authorizationStatus == .restricted {
                HStack(spacing: 8) {
                    Text("定位权限未开启，无法使用当前位置")
                        .font(.caption)
                        .foregroundStyle(Color.appDanger)
                    Spacer(minLength: 0)
                    SystemSettingsButton()
                }
            }
        }
        .card(padding: 12)
    }

    private var qrLocationTitle: String {
        switch qrLocationSource {
        case .saved: return "使用上次位置"
        case .target: return "使用活动目标点"
        case .current: return "使用当前位置"
        case .none: return "未选择位置"
        }
    }

    private func qrLocationAddress(_ flow: SignFlowModel) -> String {
        switch qrLocationSource {
        case .saved:
            guard let saved = qrSavedLocation else { return "未选择位置" }
            if !saved.address.isEmpty { return saved.address }
            if !saved.label.isEmpty { return saved.label }
            return coordinateText(latitude: saved.latitude, longitude: saved.longitude)
        case .target:
            guard let target = flow.locationDetail, target.isAvailable else { return "未选择位置" }
            let text = flow.signInfo.stringValue("locationText")
            return text.isEmpty ? coordinateText(latitude: target.latitude, longitude: target.longitude) : text
        case .current:
            if locationService.authorizationStatus == .denied || locationService.authorizationStatus == .restricted {
                return "定位权限未开启"
            }
            if !isLocationAuthorized {
                return "正在获取当前位置"
            }
            if !locationService.currentAddress.isEmpty { return locationService.currentAddress }
            if let coordinate = locationService.currentBD09 {
                return coordinateText(latitude: coordinate.latitude, longitude: coordinate.longitude)
            }
            return "正在获取当前位置"
        case .none:
            return "未选择位置"
        }
    }

    private func coordinateText(latitude: Double, longitude: Double) -> String {
        String(format: "%.5f, %.5f", latitude, longitude)
    }

    private var isLocationAuthorized: Bool {
        locationService.authorizationStatus == .authorizedWhenInUse
            || locationService.authorizationStatus == .authorizedAlways
    }

    private func configureQRCodeLocation(_ flow: SignFlowModel) {
        guard flow.signInfo.intValue("ifopenAddress") == 1 else {
            qrLocationSource = nil
            qrSavedLocation = nil
            flow.location = nil
            locationService.stop()
            return
        }
        let target = flow.locationDetail
        let saved = app.rememberedLocation(classId: flow.destination.classId)
        let validSaved = saved.flatMap { location -> StoredLocation? in
            guard let target, target.isAvailable, target.range > 0 else { return location }
            let distance = CoordinateConverter.distance(
                from: CLLocationCoordinate2D(latitude: location.latitude, longitude: location.longitude),
                to: CLLocationCoordinate2D(latitude: target.latitude, longitude: target.longitude)
            )
            return distance <= Double(target.range) ? location : nil
        }
        qrSavedLocation = validSaved
        if validSaved != nil {
            applyQRCodeLocation(.saved, flow: flow)
        } else if let target, target.isAvailable {
            applyQRCodeLocation(.target, flow: flow)
        } else {
            applyQRCodeLocation(.current, flow: flow)
        }
    }

    private func applyQRCodeLocation(_ source: QRCodeLocationSource, flow: SignFlowModel) {
        qrLocationSource = source
        switch source {
        case .saved:
            locationService.stop()
            if let saved = qrSavedLocation {
                let address = !saved.address.isEmpty
                    ? saved.address
                    : (!saved.label.isEmpty ? saved.label : coordinateText(latitude: saved.latitude, longitude: saved.longitude))
                flow.location = SignLocation(
                    latitude: saved.latitude,
                    longitude: saved.longitude,
                    address: address
                )
            } else {
                flow.location = nil
            }
        case .target:
            locationService.stop()
            if let target = flow.locationDetail, target.isAvailable {
                let text = flow.signInfo.stringValue("locationText")
                let address = text.isEmpty ? coordinateText(latitude: target.latitude, longitude: target.longitude) : text
                flow.location = SignLocation(
                    latitude: target.latitude,
                    longitude: target.longitude,
                    address: address
                )
            } else {
                flow.location = nil
            }
        case .current:
            if isLocationAuthorized, let coordinate = locationService.currentBD09 {
                let address = locationService.currentAddress.isEmpty
                    ? coordinateText(latitude: coordinate.latitude, longitude: coordinate.longitude)
                    : locationService.currentAddress
                flow.location = SignLocation(
                    latitude: coordinate.latitude,
                    longitude: coordinate.longitude,
                    address: address
                )
            } else {
                flow.location = nil
            }
            locationService.start()
        }
    }

    private func selectQRCodeLocation(_ source: QRCodeLocationSource, flow: SignFlowModel) {
        guard flow.session?.rows.isEmpty != false,
              flow.session?.isSigning != true,
              !isLiveScanning else { return }
        applyQRCodeLocation(source, flow: flow)
        guard awaitingContinuousStart, let destination = activeDestination else { return }
        guard !qrExpired else {
            awaitingContinuousStart = false
            return
        }
        if flow.location != nil {
            awaitingContinuousStart = false
            startContinuous(flow, destination: destination)
        }
    }

    private var expiredBanner: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label("二维码已过期", systemImage: "qrcode.viewfinder")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(Color.appDanger)
            Text(
                flow?.session?.rows.isEmpty == false
                    ? "当前\(actionName)进度已保留。扫描新的二维码后会自动继续为剩余账号\(actionName)。"
                    : "已选账号会保留。点击重新扫描后继续批量\(actionName)。"
            )
            .font(.caption)
            .foregroundStyle(.secondary)
            Button("打开相机扫描") { openFreshScanner() }
                .buttonStyle(SecondaryButtonStyle())
                .disabled(flow?.session?.isSigning == true || isLiveScanning)
        }
        .card()
    }

    private func primaryActionTitle(_ flow: SignFlowModel) -> String {
        if flow.session?.allSucceeded == true { return "全部账号已\(actionName)" }
        if flow.session?.rows.isEmpty == false, flow.session?.hasResumableRows == false {
            return "没有可继续账号"
        }
        if flow.selection.isEmpty { return "请选择\(actionName)账号" }
        if flow.signInfo.intValue("ifopenAddress") == 1, flow.location == nil { return "正在获取当前位置" }
        if let session = flow.session, !session.rows.isEmpty { return "继续剩余账号\(actionName)" }
        return "为 \(flow.selection.count) 个账号\(actionName)"
    }

    private func currentSignedMessage(_ flow: SignFlowModel) -> String {
        let signed = flow.isSignOut ? "已签退" : "已签到"
        if !flow.hasSelectableOtherAccounts {
            return "当前账号\(signed)，且没有可代签的其他账号"
        }
        if flow.selection.isEmpty {
            return "当前账号\(signed)，可选择其他账号\(actionName)"
        }
        return "当前账号\(signed)，将为已选的其他账号\(actionName)"
    }

    private var liveScannerCard: some View {
        VStack(spacing: 8) {
            QRScannerView(
                isContinuous: true,
                controller: scannerController,
                onCode: { code in
                    guard !isInputBusy else { return }
                    handleLiveCode(code)
                },
                onFailure: { message in liveError = message }
            )
            .id(cameraRetryToken)
            .frame(height: 240)
            .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
            QRScannerControlsBar(controls: scannerController)

            Text("保持取景。老师刷新二维码后，会自动使用新码继续剩余账号\(actionName)。")
                .font(.caption)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)

            if isRecognizingImage {
                HStack(spacing: 8) {
                    ProgressView()
                    Text("正在识别图片中的二维码")
                        .font(.caption)
                }
            }
            HStack(spacing: 10) {
                Button("相册识别") {
                    photoError = nil
                    showPhotoPicker = true
                }
                .buttonStyle(SecondaryButtonStyle())
                .disabled(isRecognizingImage || showCodeSelection)
                Button("手动输入新二维码") {
                    showManualInput = true
                }
                .buttonStyle(SecondaryButtonStyle())
                .disabled(isRecognizingImage || showCodeSelection)
            }

            if let liveError {
                Text(liveError)
                    .font(.caption)
                    .foregroundStyle(Color.appDanger)
                    .multilineTextAlignment(.center)
            }
            if liveError == QRScannerNotice.cameraPermissionDenied {
                SystemSettingsButton()
            }
            if let photoError {
                Text(photoError)
                    .font(.caption)
                    .foregroundStyle(Color.appDanger)
                    .multilineTextAlignment(.center)
            }
        }
        .card(padding: 10)
    }

    private func startContinuous(_ flow: SignFlowModel, destination: SignDestination) {
        guard let payload, !payload.isStatic else { return }
        guard !qrExpired else { return }
        if flow.needsFaceSelection {
            pendingContinuousAfterFace = true
            showFaceSheet = true
            return
        }
        pendingContinuousAfterFace = false
        guard !flow.selection.isEmpty else {
            app.toast = ToastMessage(text: "请至少选择一个账号", isError: true)
            return
        }
        if flow.signInfo.intValue("ifopenAddress") == 1, flow.location == nil {
            awaitingContinuousStart = true
            app.toast = ToastMessage(
                text: "正在获取\(actionName)位置，获取后自动开始连续\(actionName)",
                isError: false
            )
            return
        }
        awaitingContinuousStart = false
        liveFeed.reset(payload)
        liveError = nil
        qrExpired = false
        isLiveScanning = true
        let signLocation = flow.location
        flow.session?.qrPayloadProvider = { expired in
            await liveFeed.waitForFresh(excluding: expired?.enc)
        }
        let input: @MainActor (AccountChoice, ChaoxingClient) async throws -> SignPayload = { account, client in
            let faceID = try await flow.faceObjectID(for: account, client: client)
            return SignPayload(
                location: signLocation,
                faceObjectID: faceID,
                qrPayload: liveFeed.latest ?? payload
            )
        }
        flow.startOrResumeSign(makePayload: input)
    }

    private func stopContinuous(_ flow: SignFlowModel) {
        flow.session?.qrPayloadProvider = nil
        liveFeed.cancel()
        flow.session?.cancel()
        isLiveScanning = false
    }

    private func handleManualContinuousCode(_ code: String) {
        if isLiveScanning {
            handleLiveCode(code)
        } else {
            handleScannedCode(code)
        }
    }

    private func handleLiveCode(_ code: String) {
        guard !showManualInput else { return }
        guard let parsed = try? SignHelper.parseQRCode(code) else {
            liveError = "二维码解析失败"
            return
        }
        if let message = validateScannedPayload(
            parsed,
            requireActiveDestination: false,
            allowsStatic: false
        ) {
            liveError = message
            return
        }
        liveError = nil
        photoError = nil
        payload = parsed
        qrExpired = false
        liveFeed.push(parsed)
    }

    private func validateScannedPayload(
        _ parsed: QRCodePayload,
        requireActiveDestination: Bool,
        allowsStatic: Bool
    ) -> String? {
        if parsed.isStatic, !allowsStatic {
            return requireActiveDestination ? "当前活动需要扫描动态二维码" : "静态二维码不支持连续扫码"
        }
        guard let currentActiveId = activeDestination?.activeId else {
            return requireActiveDestination ? "当前\(actionName)活动信息缺失，请重新扫描" : nil
        }
        guard let qrActiveId = parsed.aid else {
            return "二维码缺少\(actionName)活动信息"
        }
        guard qrActiveId == currentActiveId else {
            return "二维码不属于当前\(actionName)活动"
        }
        return nil
    }

    private func handleScannedCode(_ code: String) {
        guard !isPreparing, !showManualInput else { return }
        errorMessage = nil
        photoError = nil
        if coordinator.continuation != nil {
            do {
                let parsed = try SignHelper.parseQRCode(code)
                if let message = validateScannedPayload(
                    parsed,
                    requireActiveDestination: true,
                    allowsStatic: payload?.isStatic == true || activeDestination?.staticQRCode != nil
                ) {
                    errorMessage = message
                    return
                }
                payload = parsed
                qrExpired = false
                coordinator.resolve(parsed)
            } catch {
                errorMessage = app.message(for: error, isSignOut: isSignOutContext)
            }
            return
        }
        coordinator.isScanning = false
        if let url = URL(string: code), OtherUserService.parseImportURL(url) != nil {
            Task {
                await app.handleImportURL(url)
                dismiss()
            }
            return
        }
        if code.hasPrefix("cxsignfaker://import") {
            if let url = URL(string: code), let shared = OtherUserService.parseImportURL(url) {
                Task {
                    await app.importShared(shared)
                    dismiss()
                }
                return
            }
        }
        do {
            let parsed = try SignHelper.parseQRCode(code)
            if waitingForContinuousCode, parsed.isStatic {
                errorMessage = "静态二维码不支持连续扫码，请扫描动态二维码"
                return
            }
            preflightStatus = nil
            payload = parsed
            if waitingForContinuousCode { isPreparing = true }
            preparationTask?.cancel()
            preparationTask = Task { await prepare(parsed) }
        } catch {
            errorMessage = app.message(for: error, isSignOut: isSignOutContext)
        }
    }

    private func prepare(_ parsed: QRCodePayload) async {
        initializePreselectionIfNeeded()
        let selectedBeforeScan = preselectedAccountIDs
        let shouldContinue = pendingContinuous
        awaitingContinuousStart = false
        let shouldContinueForOthers = pendingForOthers
        pendingContinuous = false
        pendingForOthers = false
        waitingForContinuousCode = false
        currentAlreadySigned = false
        guard let client = app.client else {
            isPreparing = false
            restoreContinuousWaiting(shouldContinue)
            errorMessage = "登录已失效，请重新登录"
            return
        }
        isPreparing = true
        qrExpired = false
        do {
            let resolved = try await SignHelper.destination(fromQR: parsed, client: client)
            guard !Task.isCancelled else {
                isPreparing = false
                return
            }
            if resolved.kind != .qrCode {
                isPreparing = false
                if shouldContinue {
                    restoreContinuousWaiting(true)
                    errorMessage = "这不是二维码\(resolved.actionName)活动，请重新扫描"
                    return
                }
                app.open(resolved)
                dismiss()
                return
            }
            activeDestination = resolved
            let model = SignFlowModel(app: app, destination: resolved)
            flow = model
            await model.load()
            guard !Task.isCancelled else {
                isPreparing = false
                return
            }
            if let loadError = model.errorMessage {
                isPreparing = false
                flow = nil
                activeDestination = nil
                payload = nil
                coordinator.holder = nil
                qrExpired = false
                qrLocationSource = nil
                qrSavedLocation = nil
                locationService.stop()
                errorMessage = loadError
                pendingForOthers = shouldContinueForOthers
                restoreContinuousWaiting(shouldContinue)
                return
            }
            configureQRCodeLocation(model)
            let wasAlreadySigned = model.status == .alreadySigned
            if wasAlreadySigned {
                model.allowSignForOthers()
                currentAlreadySigned = true
            } else if shouldContinueForOthers {
                model.allowSignForOthers()
            }
            if model.status == .ready {
                model.applySelection(selectedBeforeScan)
                preselectedAccountIDs = model.selection
            }
            isPreparing = false
            if shouldContinue {
                if parsed.isStatic {
                    app.toast = ToastMessage(text: "静态二维码不支持连续扫码，请扫描动态二维码", isError: true)
                } else if model.status == .ready,
                          !model.selection.isEmpty {
                    startContinuous(model, destination: resolved)
                }
            } else {
                beginSigningIfPossible(model, destination: resolved)
            }
        } catch {
            if Task.isCancelled {
                isPreparing = false
                return
            }
            errorMessage = app.message(for: error, isSignOut: isSignOutContext)
            isPreparing = false
            restoreContinuousWaiting(shouldContinue)
        }
    }

    private func restoreContinuousWaiting(_ shouldContinue: Bool) {
        guard shouldContinue else { return }
        pendingContinuous = true
        waitingForContinuousCode = true
    }

    private func beginSigningIfPossible(_ flow: SignFlowModel, destination: SignDestination) {
        guard flow.status == .ready,
              !qrExpired,
              flow.signInfo.intValue("ifopenAddress") != 1,
              !flow.selection.isEmpty,
              flow.session?.rows.isEmpty ?? true else { return }
        if flow.needsFaceSelection {
            showFaceSheet = true
            return
        }
        start(flow, destination: destination)
    }

    private func start(_ flow: SignFlowModel, destination: SignDestination) {
        if qrExpired {
            openFreshScanner()
            return
        }
        guard let payload else { return }
        if flow.signInfo.intValue("ifopenAddress") == 1, flow.location == nil {
            app.toast = ToastMessage(text: "正在获取当前位置，请稍候", isError: false)
            return
        }
        if flow.needsFaceSelection {
            showFaceSheet = true
            return
        }
        let holder = QRPayloadHolder(payload: payload)
        let signLocation = flow.location
        coordinator.holder = holder
        flow.startSign { account, client in
            let faceID = try await flow.faceObjectID(for: account, client: client)
            return SignPayload(
                location: signLocation,
                faceObjectID: faceID,
                qrPayload: holder.payload
            )
        }
    }

    private func openFreshScanner() {
        guard !coordinator.isScanning, !isLiveScanning, let payload, activeDestination != nil else { return }
        if let flow, flow.session?.rows.isEmpty ?? true {
            preselectedAccountIDs = flow.selection
        }
        if let holder = coordinator.holder {
            holder.payload = payload
        } else {
            coordinator.holder = QRPayloadHolder(payload: payload)
        }
        freshScanTask?.cancel()
        freshScanTask = Task {
            guard let fresh = await coordinator.requestFresh() else { return }
            guard !Task.isCancelled else { return }
            self.payload = fresh
            self.qrExpired = false
            liveFeed.reset(fresh)
            coordinator.holder?.payload = fresh
            guard let flow, let destination = activeDestination else { return }
            if flow.session?.isSigning == true { return }
            flow.session?.qrPayloadProvider = nil
            if flow.session?.rows.isEmpty ?? true {
                flow.applySelection(preselectedAccountIDs)
                preselectedAccountIDs = flow.selection
                beginSigningIfPossible(flow, destination: destination)
            } else {
                flow.session?.resumeUnfinished()
            }
        }
    }

    private func resetForNewQRCode() {
        liveFeed.cancel()
        flow?.session?.cancel()
        flow = nil
        activeDestination = nil
        payload = nil
        qrExpired = false
        preflightStatus = nil
        currentAlreadySigned = false
        waitingForContinuousCode = false
        pendingContinuous = false
        pendingForOthers = false
        isLiveScanning = false
        awaitingContinuousStart = false
        qrLocationSource = nil
        qrSavedLocation = nil
        locationService.stop()
        errorMessage = nil
        photoError = nil
        showCodeSelection = false
        coordinator.isScanning = true
    }
}

@MainActor
@Observable
final class QRScanCoordinator {
    var isScanning = false
    var continuation: CheckedContinuation<QRCodePayload?, Never>?
    var holder: QRPayloadHolder?

    func requestFresh() async -> QRCodePayload? {
        guard continuation == nil else { return nil }
        return await withCheckedContinuation { continuation in
            self.continuation = continuation
            self.isScanning = true
        }
    }

    func resolve(_ payload: QRCodePayload) {
        holder?.payload = payload
        let continuation = continuation
        self.continuation = nil
        isScanning = false
        continuation?.resume(returning: payload)
    }

    func cancelPending() {
        let continuation = continuation
        self.continuation = nil
        isScanning = false
        continuation?.resume(returning: nil)
    }
}

@MainActor
@Observable
final class QRPayloadFeed {
    private(set) var latest: QRCodePayload?
    private var blocked: Set<String> = []
    private var waiters: [CheckedContinuation<QRCodePayload?, Never>] = []
    private var isCancelled = false

    func reset(_ payload: QRCodePayload) {
        cancel()
        latest = payload
        blocked = []
        isCancelled = false
    }

    func push(_ payload: QRCodePayload) {
        guard !isCancelled else { return }
        if let enc = payload.enc {
            guard !blocked.contains(enc), latest?.enc != enc else { return }
        }
        latest = payload
        resumeWaiters()
    }

    func waitForFresh(excluding enc: String?) async -> QRCodePayload? {
        guard !isCancelled else { return nil }
        if let enc {
            blocked.insert(enc)
        }
        if let latest, latest.enc != enc {
            return latest
        }
        return await withCheckedContinuation { continuation in
            waiters.append(continuation)
        }
    }

    func cancel() {
        isCancelled = true
        let pending = waiters
        waiters.removeAll()
        pending.forEach { $0.resume(returning: nil) }
    }

    private func resumeWaiters() {
        let pending = waiters
        waiters.removeAll()
        pending.forEach { $0.resume(returning: latest) }
    }
}

@MainActor
final class QRPayloadHolder {
    var payload: QRCodePayload

    init(payload: QRCodePayload) {
        self.payload = payload
    }
}
