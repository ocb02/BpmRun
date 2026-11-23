import AuthenticationServices
import BpmSpotify
import SwiftUI

struct SettingsView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.webAuthenticationSession) private var webAuthenticationSession
    @State private var isLoggingIn = false

    var body: some View {
        @Bindable var model = model

        NavigationStack {
            List {
                Section {
                    NavigationLink {
                        NumberEditor(title: "최고 심박수", unit: "회/분", value: $model.hrMax, range: 140...220,
                                     note: "건강 앱에 기록된 가장 높은 심박수")
                    } label: {
                        valueRow("최고 심박수", Int(model.hrMax))
                    }
                    NavigationLink {
                        NumberEditor(title: "평소 걸음 수", unit: "분당", value: $model.baselineCadence, range: 140...200,
                                     note: "편한 페이스로 달릴 때 1분에 걷는 걸음 수")
                    } label: {
                        valueRow("평소 걸음 수 (분당)", Int(model.baselineCadence))
                    }
                }
                .listRowBackground(Theme.card)

                Section {
                    spotifyRow
                    NavigationLink {
                        PlaylistMappingView()
                    } label: {
                        HStack {
                            Text("플레이리스트")
                            Spacer()
                            Text("\(AppModel.bandCount)개 중 \(model.mappedCount)개").foregroundStyle(Theme.secondary)
                        }
                    }
                    .disabled(!model.isLoggedIn)
                } footer: {
                    if let error = model.spotifyError {
                        Text(error).foregroundStyle(Theme.warn)
                    }
                }
                .listRowBackground(Theme.card)

                Section {
                } footer: {
                    Text("개발용 설치 · 7일마다 Xcode에서 다시 설치")
                        .frame(maxWidth: .infinity)
                }
            }
            .scrollContentBackground(.hidden)
            .background(Theme.background)
            .navigationTitle("설정")
        }
    }

    private func valueRow(_ title: String, _ value: Int) -> some View {
        HStack {
            Text(title)
            Spacer()
            Text("\(value)").font(Theme.number(20)).foregroundStyle(Theme.text)
        }
    }

    @ViewBuilder
    private var spotifyRow: some View {
        HStack {
            Text("Spotify")
            Spacer()
            if !model.hasSpotifyConfig {
                Text("Client ID 없음").foregroundStyle(Theme.warn)
            } else if model.isLoggedIn {
                Text("연결됨").foregroundStyle(Theme.secondary)
                Button("로그아웃") { Task { await model.logout() } }
                    .foregroundStyle(Theme.heart)
                    .buttonStyle(.borderless)
            } else {
                Button(isLoggingIn ? "연결 중…" : "연결하기") { Task { await login() } }
                    .buttonStyle(.borderless)
                    .disabled(isLoggingIn)
            }
        }
        .frame(minHeight: 44)
    }

    private func login() async {
        guard let request = model.makeAuthorizationRequest() else { return }
        isLoggingIn = true
        defer { isLoggingIn = false }
        do {
            let callback = try await webAuthenticationSession.authenticate(
                using: request.url, callbackURLScheme: "bpmrun", preferredBrowserSession: .shared)
            await model.completeLogin(request, callback: callback)
        } catch {
            model.reportLoginFailure()
        }
    }
}

/// 숫자 하나를 고치는 화면.
struct NumberEditor: View {
    let title: String
    let unit: String
    @Binding var value: Double
    let range: ClosedRange<Double>
    let note: String

    var body: some View {
        VStack(spacing: 24) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text("\(Int(value))").font(Theme.number(96))
                Text(unit).foregroundStyle(Theme.secondary)
            }
            .accessibilityElement(children: .combine)
            Stepper(title, value: $value, in: range, step: 1)
                .labelsHidden()
            Text(note).font(.footnote).foregroundStyle(Theme.secondary)
            Spacer()
        }
        .padding(.top, 40)
        .frame(maxWidth: .infinity)
        .background(Theme.background)
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
    }
}
