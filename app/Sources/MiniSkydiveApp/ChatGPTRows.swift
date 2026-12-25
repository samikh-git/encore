import AppKit
import MiniSkydiveKit
import SwiftUI

/// The Model page for the ChatGPT plan: one button to sign in, then the model. Nothing to type.
struct ChatGPTRows: View {
    @ObservedObject var vm: MiniSkydiveViewModel
    @State private var account = ChatGPTAccount()
    @State private var busy = false

    var body: some View {
        Group {
            PageRow(name: "Account", note: note) {
                HStack(spacing: 16) {
                    switch account.state {
                    case .ready:
                        Text(account.email.isEmpty ? "Signed in" : account.email).font(.body13).foregroundStyle(Ink.text)
                        Button("Sign out") { ask(.signOut) }.buttonStyle(WordButton())
                    case .waiting:
                        Text("Waiting for your browser").font(.body13).foregroundStyle(Ink.text)
                        Button("Open the page again") { ask(.signIn) }.buttonStyle(WordButton())
                        Button("Cancel") { ask(.signOut) }.buttonStyle(WordButton())
                    case .signedOut:
                        Button("Continue with ChatGPT") { ask(.signIn) }.buttonStyle(BlockButton())
                    }
                }
                .disabled(busy || vm.connection != .connected)
            }
            if account.state == .ready {
                PageRow(name: "Model") {
                    WordPicker(selection: $vm.llmModel, options: account.models.prefix(3).map { ($0.id, $0.name) })
                }
                PageRow(name: "Usage", note: "Encore shares your plan's limits with ChatGPT and Codex. You can set a limit for Encore there.") {
                    Button("Open ChatGPT usage") { NSWorkspace.shared.open(URL(string: "https://chatgpt.com/settings/usage")!) }
                        .buttonStyle(WordButton())
                }
            }
        }
        .task(id: vm.connection == .connected) { await follow() }
    }

    private var note: String {
        if vm.connection != .connected { return "Encore is still starting." }
        if !account.problem.isEmpty { return account.problem }
        switch account.state {
        case .ready: return "What you ask and pictures of your screen go to OpenAI. The sign-in is kept on this Mac."
        case .waiting: return "Allow Encore to use your ChatGPT plan on OpenAI's page."
        case .signedOut: return "Needs ChatGPT Go, Plus, Pro or Business. A free account can't be used. No API key."
        }
    }

    private func ask(_ what: ChatGPTAccount.Request) {
        busy = true
        Task {
            if let now = await ChatGPTAccount.ask(what, wsURL: vm.agentURL) { show(now) }
            busy = false
        }
    }

    /// Looks once, and then every second while the browser is open.
    private func follow() async {
        while !Task.isCancelled {
            if vm.connection == .connected, !busy, let now = await ChatGPTAccount.ask(.look, wsURL: vm.agentURL), !busy { show(now) }
            repeat { try? await Task.sleep(for: .seconds(1)) } while !Task.isCancelled && account.state != .waiting
        }
    }

    private func show(_ now: ChatGPTAccount) {
        let justSignedIn = account.state == .waiting && now.state == .ready
        account = now
        guard now.state == .ready, vm.llmDialect == "chatgpt" else { return }
        vm.llmModel = now.model(keeping: vm.llmModel)
        if justSignedIn { vm.applyConfig() }  // signing in was the choice, so there is nothing left to save
    }
}
