import MessageUI
import SwiftUI

/// Mail owns editing and its final Send button. No mailto URL, automatic
/// send path or change to any independent promise.
struct IslandMailReview: View {
    let mail: IslandMail
    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var auth = AuthService.shared

    var body: some View {
        if auth.currentUser?.id == mail.scope, !auth.isDemoExpired {
            if MFMailComposeViewController.canSendMail() {
                MailComposer(mail: mail) { result in
                    if StorageService.shared.accountScope == mail.scope {
                        let message: String
                        switch result {
                        case .sent: message = "Queued in Mail"
                        case .saved: message = "Saved in Mail"
                        case .cancelled: message = "Email cancelled"
                        default: message = "Mail couldn’t queue the email"
                        }
                        LiveActivityService.shared.showToolCard(.init(kind: .email, line1: message, line2: "", iconName: "envelope"))
                    }
                    dismiss()
                }.ignoresSafeArea()
            } else {
                NavigationStack {
                    List {
                        Section("Mail is unavailable. Nothing was sent.") {
                            Text("Set up Apple Mail or copy these details to your email app.")
                        }
                        Section("To") { Text(mail.recipient) }
                        Section("Subject") { Text(mail.subject) }
                        Section("Body") { Text(mail.body) }
                    }
                    .textSelection(.enabled)
                    .navigationTitle("Review email")
                    .toolbar { Button("Close") { dismiss() } }
                }
            }
        }
    }
}

private struct MailComposer: UIViewControllerRepresentable {
    let mail: IslandMail
    let finish: (MFMailComposeResult) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(finish) }
    func makeUIViewController(context: Context) -> MFMailComposeViewController {
        let controller = MFMailComposeViewController()
        controller.setToRecipients([mail.recipient])
        controller.setSubject(mail.subject)
        controller.setMessageBody(mail.body, isHTML: false)
        controller.mailComposeDelegate = context.coordinator
        return controller
    }
    func updateUIViewController(_ controller: MFMailComposeViewController, context: Context) {}

    final class Coordinator: NSObject, MFMailComposeViewControllerDelegate {
        let finish: (MFMailComposeResult) -> Void
        init(_ finish: @escaping (MFMailComposeResult) -> Void) { self.finish = finish }
        func mailComposeController(_ controller: MFMailComposeViewController, didFinishWith result: MFMailComposeResult, error: Error?) {
            finish(error == nil ? result : .failed)
        }
    }
}
