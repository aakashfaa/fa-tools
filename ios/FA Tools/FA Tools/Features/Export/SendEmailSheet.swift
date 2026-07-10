//
//  SendEmailSheet.swift
//  FA Tools
//
//  Sends the generated .docx report directly to arbitrary recipient(s) from
//  the backend (via EmailService / the send-field-report-email Edge
//  Function) - distinct from MailComposeView's MVP "send to myself" native
//  Mail flow. Useful for dispatching to a client or contractor's address
//  without the field worker's device needing Mail configured, or the
//  recipient needing the sender's own inbox involved.
//
//  Self-contained: owns its own recipient/subject/message state and
//  loading/success/error presentation. Wire-up point is
//  Features/Preview/ReportPreviewView.swift, next to "Export & Email to
//  Myself".
//

import SwiftUI

struct SendEmailSheet: View {
    let docxData: Data
    let fileName: String
    let defaultSubject: String

    @Environment(\.dismiss) private var dismiss

    @State private var recipientsText = ""
    @State private var subject: String
    @State private var message = ""
    @State private var isSending = false
    @State private var errorMessage: String?
    @State private var sentRecipients: [String]?

    init(docxData: Data, fileName: String, defaultSubject: String) {
        self.docxData = docxData
        self.fileName = fileName
        self.defaultSubject = defaultSubject
        _subject = State(initialValue: defaultSubject)
    }

    private var parsedRecipients: [String] {
        recipientsText
            .components(separatedBy: CharacterSet(charactersIn: ",;\n"))
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
    }

    private var canSend: Bool {
        !isSending
            && !parsedRecipients.isEmpty
            && !subject.trimmingCharacters(in: .whitespaces).isEmpty
    }

    var body: some View {
        NavigationStack {
            Group {
                if let sentRecipients {
                    successView(sentRecipients)
                } else {
                    formView
                }
            }
            .background(FAColor.appBackground.ignoresSafeArea())
            .navigationTitle("Send Report by Email")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    if sentRecipients == nil {
                        Button("Cancel") { dismiss() }
                            .disabled(isSending)
                    }
                }
            }
        }
    }

    private var formView: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                attachmentBadge

                FACard {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("RECIPIENTS").font(FATextStyle.label).foregroundStyle(FAColor.midGray)
                        placeholderTextEditor(
                            text: $recipientsText,
                            placeholder: "name@example.com, another@example.com",
                            minHeight: 70
                        )
                        .keyboardType(.emailAddress)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        Text("Separate multiple addresses with commas or new lines.")
                            .font(FATextStyle.caption)
                            .foregroundStyle(FAColor.midGray)
                    }
                }

                FACard {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("SUBJECT").font(FATextStyle.label).foregroundStyle(FAColor.midGray)
                        TextField("", text: $subject)
                            .font(FATextStyle.body)
                    }
                }

                FACard {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("MESSAGE (OPTIONAL)").font(FATextStyle.label).foregroundStyle(FAColor.midGray)
                        placeholderTextEditor(
                            text: $message,
                            placeholder: "Add a note for the recipient\u{2026}",
                            minHeight: 90
                        )
                    }
                }

                if let errorMessage {
                    Text(errorMessage)
                        .font(FATextStyle.caption)
                        .foregroundStyle(FAColor.destructive)
                }

                Button {
                    Task { await send() }
                } label: {
                    if isSending {
                        ProgressView().tint(.white)
                    } else {
                        Label("Send Email", systemImage: "paperplane.fill")
                    }
                }
                .buttonStyle(FAPrimaryButtonStyle())
                .disabled(!canSend)
            }
            .padding(20)
        }
        .scrollDismissesKeyboard(.interactively)
    }

    private var attachmentBadge: some View {
        HStack(spacing: 8) {
            Image(systemName: "paperclip")
                .foregroundStyle(FAColor.accentOrange)
            Text(fileName)
                .font(FATextStyle.caption)
                .foregroundStyle(FAColor.navy)
            Spacer()
        }
    }

    private func placeholderTextEditor(text: Binding<String>, placeholder: String, minHeight: CGFloat) -> some View {
        ZStack(alignment: .topLeading) {
            if text.wrappedValue.isEmpty {
                Text(placeholder)
                    .font(FATextStyle.body)
                    .foregroundStyle(FAColor.midGray)
                    .padding(.top, 8)
                    .padding(.leading, 5)
                    .allowsHitTesting(false)
            }
            TextEditor(text: text)
                .font(FATextStyle.body)
                .scrollContentBackground(.hidden)
        }
        .frame(minHeight: minHeight)
    }

    private func successView(_ recipients: [String]) -> some View {
        VStack(spacing: 16) {
            Spacer()
            Image(systemName: "checkmark.circle.fill")
                .font(.system(size: 48))
                .foregroundStyle(FAColor.accentOrange)
            Text("Report Sent")
                .font(FATextStyle.cardTitle)
                .foregroundStyle(FAColor.navy)
            Text("Sent to \(recipients.joined(separator: ", "))")
                .font(FATextStyle.body)
                .foregroundStyle(FAColor.midGray)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 24)
            Spacer()
            Button("Done") { dismiss() }
                .buttonStyle(FAPrimaryButtonStyle())
                .padding(.horizontal, 40)
        }
        .padding(.bottom, 24)
    }

    private func send() async {
        errorMessage = nil
        isSending = true
        defer { isSending = false }
        let recipients = parsedRecipients
        do {
            try await EmailService.sendReportEmail(
                docxData: docxData,
                fileName: fileName,
                recipients: recipients,
                subject: subject.trimmingCharacters(in: .whitespaces),
                message: message
            )
            sentRecipients = recipients
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}

#Preview {
    SendEmailSheet(
        docxData: Data(),
        fileName: "Field Report FR-002.docx",
        defaultSubject: "Field Report FR-002 - Sample Project"
    )
}
