import SwiftUI

struct LoginView: View {
    @Environment(AppModel.self) private var app
    @State private var phone = ""
    @State private var password = ""
    @State private var showPassword = false
    @State private var isRetrying = false
    @FocusState private var focusedField: Field?

    private enum Field {
        case phone
        case passwordSecure
        case passwordPlain
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                VStack(alignment: .leading, spacing: 10) {
                    BrandMark(size: 64)
                        .padding(.top, 36)
                    Text("登录学习通")
                        .font(.system(.largeTitle, design: .rounded).weight(.bold))
                    Text("随地大小签需要你的学习通账号来完成签到。账号信息仅保存在本机。")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .lineSpacing(3)
                }

                VStack(spacing: 14) {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("手机号")
                            .font(.footnote.weight(.semibold))
                            .foregroundStyle(.secondary)
                        TextField("学习通手机号", text: $phone)
                            .keyboardType(.numberPad)
                            .textContentType(.telephoneNumber)
                            .focused($focusedField, equals: .phone)
                            .padding(.horizontal, 14)
                            .frame(minHeight: 50)
                            .background(Color.appElevated)
                            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                    }

                    VStack(alignment: .leading, spacing: 6) {
                        Text("密码")
                            .font(.footnote.weight(.semibold))
                            .foregroundStyle(.secondary)
                        HStack(spacing: 10) {
                            ZStack(alignment: .leading) {
                                SecureField("学习通密码", text: $password)
                                    .focused($focusedField, equals: .passwordSecure)
                                    .frame(minHeight: 50)
                                    .opacity(showPassword ? 0 : 1)
                                    .allowsHitTesting(!showPassword)
                                    .accessibilityHidden(showPassword)

                                TextField("学习通密码", text: $password)
                                    .focused($focusedField, equals: .passwordPlain)
                                    .frame(minHeight: 50)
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
                        .padding(.horizontal, 14)
                        .frame(minHeight: 50)
                        .background(Color.appElevated)
                        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))

                        Text("密码长度 8-16 位，与学习通登录密码一致")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }

                    Button {
                        focusedField = nil
                        Task { await app.login(phone: phone, password: password) }
                    } label: {
                        HStack(spacing: 8) {
                            if app.isLoggingIn {
                                ProgressView().tint(.primary)
                            }
                            Text(app.isLoggingIn ? "正在登录" : "登录")
                        }
                    }
                    .buttonStyle(PrimaryButtonStyle(isEnabled: !app.isLoggingIn && !phone.isEmpty && !password.isEmpty))
                    .disabled(app.isLoggingIn || phone.isEmpty || password.isEmpty)
                }
                .card()

                if let error = app.loginError {
                    VStack(alignment: .leading, spacing: 10) {
                        Label("登录失败", systemImage: "exclamationmark.triangle.fill")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(Color.appDanger)
                        Text(error)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                        if app.data.loginSession != nil {
                            Button {
                                guard !isRetrying else { return }
                                isRetrying = true
                                Task {
                                    await app.bootstrap()
                                    isRetrying = false
                                }
                            } label: {
                                HStack {
                                    if isRetrying { ProgressView() }
                                    Text("尝试重新自动登录")
                                }
                            }
                            .buttonStyle(SecondaryButtonStyle())
                        }
                    }
                    .card()
                }

                VStack(alignment: .leading, spacing: 6) {
                    Label("安全提示", systemImage: "lock.shield")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(Color.appTeal)
                    Text("会话 Cookie 与传输加密后的密码保存在应用沙盒内，已开启文件级数据保护，并排除于 iCloud 备份。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineSpacing(2)
                }
                .card()

                HStack {
                    Text("版本 \(AppInfo.version) (\(AppInfo.build))")
                    Spacer()
                    Text("AGPL-3.0")
                }
                .font(.caption)
                .foregroundStyle(.secondary)
                .padding(.bottom, 28)
            }
            .padding(.horizontal, 22)
            .readableWidth()
        }
        .scrollIndicators(.hidden)
        .scrollDismissesKeyboard(.immediately)
        .toolbar {
            ToolbarItemGroup(placement: .keyboard) {
                Spacer()
                Button("完成") { focusedField = nil }
            }
        }
        .onAppear {
            if phone.isEmpty {
                phone = app.prefillPhone
            }
        }
        .onChange(of: app.loginError) { _, message in
            if let message {
                AccessibilityAnnouncement.announce("登录失败，\(message)")
            }
        }
    }
}

enum AppInfo {
    static var version: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1.2.3"
    }

    static var build: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "6"
    }
}
