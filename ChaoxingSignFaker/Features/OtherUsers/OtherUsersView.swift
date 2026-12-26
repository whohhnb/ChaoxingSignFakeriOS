import SwiftUI

struct OtherUsersView: View {
    @Environment(AppModel.self) private var app
    @State private var shareSession: StoredSession?
    @State private var showScanner = false
    @State private var showAddSheet = false
    @State private var deleteTarget: StoredSession?
    @State private var resetTarget: StoredSession?

    var body: some View {
        ScrollView {
            VStack(spacing: 16) {
                header
                selfCard
                otherUsersSection
                addCard
            }
            .padding(.horizontal, AppTheme.pagePadding)
            .readableWidth()
            .padding(.bottom, 28)
        }
        .background(Color.appPage)
        .navigationTitle("代签")
        .navigationBarTitleDisplayMode(.large)
        .fullScreenCover(isPresented: $showScanner) {
            QRScannerScreen(onCode: handleImportCode, onFailure: { _ in })
        }
        .sheet(item: $shareSession) { session in
            ShareQRSheet(session: session)
        }
        .sheet(isPresented: $showAddSheet) {
            AddOtherUserSheet { showScanner = true }
        }
        .alert("删除代签用户？", isPresented: Binding(
            get: { deleteTarget != nil },
            set: { if !$0 { deleteTarget = nil } }
        )) {
            Button("取消", role: .cancel) { deleteTarget = nil }
            Button("删除", role: .destructive) {
                if let target = deleteTarget { app.deleteOtherUser(target.phoneNumber) }
                deleteTarget = nil
            }
        } message: {
            Text(deleteTarget?.name ?? "")
        }
        .alert("重置签到设备码？", isPresented: Binding(
            get: { resetTarget != nil },
            set: { if !$0 { resetTarget = nil } }
        )) {
            Button("取消", role: .cancel) { resetTarget = nil }
            Button("重置") {
                if let target = resetTarget { app.resetDeviceCode(for: target.phoneNumber) }
                resetTarget = nil
            }
        } message: {
            Text("当提示「同一设备不允许重复签到」时，可为该账号生成新的设备码。")
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("扫描同学的分享二维码，或粘贴导入链接。所有账号会一并保存在本机。")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .lineSpacing(2)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.top, 6)
    }

    private var selfCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 12) {
                AsyncAvatar(url: app.client?.profile?.pictureURL ?? "", name: app.displayName, size: 48)
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(app.displayName)
                            .font(.system(.headline, design: .rounded))
                        Pill(text: "我", color: .appTeal)
                    }
                    Text(app.client?.phoneNumber ?? "")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
            }
            Button {
                shareSession = app.data.loginSession
            } label: {
                HStack {
                    Image(systemName: "qrcode")
                    Text("生成我的代签二维码")
                }
            }
            .buttonStyle(SecondaryButtonStyle())
            Text("二维码包含你的学习通会话凭据，请仅分享给可信的人。")
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
        .card()
    }

    private var otherUsersSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            SectionHeader(title: "已添加账号", subtitle: "\(app.data.otherUsers.count) 个代签账号")
            if app.data.otherUsers.isEmpty {
                EmptyStateView(
                    icon: "person.2",
                    title: "还没有代签账号",
                    message: "让对方打开「代签」页生成二维码，扫码即可导入。"
                )
                .card()
            } else {
                ForEach(app.data.otherUsers) { session in
                    HStack(spacing: 12) {
                        ZStack {
                            Circle().fill(Color.appPurple.opacity(0.14))
                            Text(String(session.name.prefix(1)))
                                .font(.system(.headline, design: .rounded))
                                .foregroundStyle(Color.appPurple)
                        }
                        .frame(width: 44, height: 44)

                        VStack(alignment: .leading, spacing: 3) {
                            HStack(spacing: 6) {
                                Text(session.name)
                                    .font(.subheadline.weight(.semibold))
                                if session.isObsoleteSession {
                                    Pill(text: "会话过期", color: .appDanger)
                                }
                                if session.isDeviceCodeDuplicatedSignBefore {
                                    Pill(text: "设备码已重置", color: .appWarning)
                                }
                            }
                            Text(session.maskedPhone)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Menu {
                            Button("以此账号查看课程") {
                                Task { await app.enterCloneSession(phoneNumber: session.phoneNumber) }
                            }
                            .disabled(app.isCloneSession)
                            Button("分享二维码") { shareSession = session }
                            Button("重置设备码") { resetTarget = session }
                            Divider()
                            Button("删除", role: .destructive) { deleteTarget = session }
                        } label: {
                            Image(systemName: "ellipsis.circle")
                                .font(.system(size: 20))
                                .foregroundStyle(.secondary)
                                .frame(width: 44, height: 44)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(PressableButtonStyle())
                        .accessibilityLabel("更多操作")
                    }
                    .card(padding: 12)
                }
            }
        }
    }

    private var addCard: some View {
        VStack(spacing: 10) {
            Button {
                showAddSheet = true
            } label: {
                HStack {
                    Image(systemName: "link.badge.plus")
                    Text("添加或粘贴导入链接")
                }
            }
            .buttonStyle(SecondaryButtonStyle())

            Button {
                showScanner = true
            } label: {
                HStack {
                    Image(systemName: "qrcode.viewfinder")
                    Text("扫描代签二维码")
                }
            }
            .buttonStyle(PrimaryButtonStyle())
        }
    }

    private func handleImportCode(_ code: String) {
        showScanner = false
        guard let url = URL(string: code) else {
            app.toast = ToastMessage(text: "二维码内容不是有效链接", isError: true)
            return
        }
        Task { await app.handleImportURL(url) }
    }
}

struct AddOtherUserSheet: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    var onScan: () -> Void
    @State private var link = ""
    @State private var phone = ""
    @State private var password = ""
    @State private var showPassword = false
    @State private var isSubmitting = false
    @State private var errorMessage: String?
    @FocusState private var focusedField: Field?

    private enum Field {
        case phone
        case passwordSecure
        case passwordPlain
        case link
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 14) {
                    Text("用对方的手机号和密码登录一次，之后就能代签。密码只用于登录学习通，保存的是加密后的密码。")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)

                    TextField("手机号", text: $phone)
                        .keyboardType(.phonePad)
                        .textContentType(.telephoneNumber)
                        .focused($focusedField, equals: .phone)
                        .padding(.horizontal, 12)
                        .frame(minHeight: 48)
                        .background(Color.appElevated)
                        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))

                    HStack(spacing: 10) {
                        ZStack(alignment: .leading) {
                            SecureField("学习通密码", text: $password)
                                .focused($focusedField, equals: .passwordSecure)
                                .frame(minHeight: 48)
                                .opacity(showPassword ? 0 : 1)
                                .allowsHitTesting(!showPassword)
                                .accessibilityHidden(showPassword)

                            TextField("学习通密码", text: $password)
                                .focused($focusedField, equals: .passwordPlain)
                                .frame(minHeight: 48)
                                .opacity(showPassword ? 1 : 0)
                                .allowsHitTesting(showPassword)
                                .accessibilityHidden(!showPassword)
                        }
                        .textContentType(.password)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .submitLabel(.done)
                        .onSubmit { focusedField = nil }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .onChange(of: showPassword) { _, revealed in
                            guard focusedField == .passwordSecure || focusedField == .passwordPlain else { return }
                            focusedField = revealed ? .passwordPlain : .passwordSecure
                        }
                        Button {
                            showPassword.toggle()
                        } label: {
                            Image(systemName: showPassword ? "eye.slash" : "eye")
                                .font(.system(size: 15, weight: .semibold))
                                .foregroundStyle(.secondary)
                                .frame(width: 44, height: 44)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(PressableButtonStyle())
                        .accessibilityLabel(showPassword ? "隐藏密码" : "显示密码")
                    }
                    .padding(.horizontal, 12)
                    .frame(minHeight: 48)
                    .background(Color.appElevated)
                    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))

                    Button(isSubmitting ? "正在登录…" : "登录并添加") {
                        focusedField = nil
                        Task { await addByPassword() }
                    }
                    .buttonStyle(PrimaryButtonStyle(isEnabled: !phone.isEmpty && !password.isEmpty && !isSubmitting))
                    .disabled(phone.isEmpty || password.isEmpty || isSubmitting)

                    if let errorMessage {
                        Text(errorMessage)
                            .font(.caption)
                            .foregroundStyle(Color.appDanger)
                    }

                    Divider()

                    Text("或者粘贴同学分享的链接：")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)

                    TextField("导入链接", text: $link, axis: .vertical)
                        .lineLimit(2...4)
                        .focused($focusedField, equals: .link)
                        .padding(12)
                        .background(Color.appElevated)
                        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))

                    Button("从剪贴板粘贴") {
                        if let value = UIPasteboard.general.string { link = value }
                    }
                    .buttonStyle(SecondaryButtonStyle())

                    Button("导入") {
                        guard let url = URL(string: link.trimmingCharacters(in: .whitespacesAndNewlines)),
                              let shared = OtherUserService.parseImportURL(url) else {
                            errorMessage = "链接格式不正确"
                            return
                        }
                        focusedField = nil
                        dismiss()
                        Task { await app.importShared(shared) }
                    }
                    .buttonStyle(PrimaryButtonStyle(isEnabled: !link.isEmpty))
                    .disabled(link.isEmpty)

                    Button {
                        focusedField = nil
                        dismiss()
                        onScan()
                    } label: {
                        Text("扫描二维码")
                            .font(.footnote.weight(.semibold))
                            .foregroundStyle(Color.appTeal)
                            .frame(minHeight: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(PressableButtonStyle())
                }
                .padding()
            }
            .scrollDismissesKeyboard(.immediately)
            .background(Color.appPage)
            .navigationTitle("添加代签用户")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
                ToolbarItemGroup(placement: .keyboard) {
                    Spacer()
                    Button("完成") { focusedField = nil }
                }
            }
        }
        .presentationDetents([.large])
        .onChange(of: errorMessage) { _, message in
            if let message {
                AccessibilityAnnouncement.announce(message)
            }
        }
    }

    private func addByPassword() async {
        isSubmitting = true
        errorMessage = nil
        do {
            try await app.addOtherUser(phoneNumber: phone, password: password)
            dismiss()
        } catch {
            errorMessage = app.message(for: error)
        }
        isSubmitting = false
    }
}
