//
//  EmailService.swift
//  FA Tools
//
//  Sends a generated .docx report to arbitrary recipient(s) directly from the
//  backend, via the `send-field-report-email` Supabase Edge Function (which
//  in turn calls the Resend transactional email API). This is a different
//  capability from MailComposeView's MVP "send to myself" flow: no Mail app
//  or on-device account is involved, and the recipient can be anyone (a
//  client, a contractor) rather than only the signed-in user's own inbox.
//
//  Requires:
//   - A signed-in Supabase session. The Edge Function is deployed with
//     verify_jwt = true, so the platform rejects unauthenticated calls before
//     the function even runs; supabase-swift's `functions.invoke` attaches
//     the current session's access token automatically.
//   - The RESEND_API_KEY secret to be set on the Supabase project
//     (`supabase secrets set RESEND_API_KEY=...`). Until an admin does this,
//     calls fail with EmailServiceError.notConfigured - expected on first run.
//

import Foundation
import Supabase

enum EmailServiceError: LocalizedError {
    /// No signed-in Supabase session; the Edge Function requires an authenticated caller.
    case notAuthenticated
    /// The Edge Function is reachable, but the transactional email provider hasn't been
    /// set up yet (e.g. RESEND_API_KEY hasn't been set via `supabase secrets set`).
    /// Carries the raw server message for logging/debugging.
    case notConfigured(String)
    /// The request itself was rejected as invalid (bad recipient address, missing
    /// subject, etc). The message is safe to show to the user as-is.
    case invalidRequest(String)
    /// The Edge Function reached the email provider, but the send failed.
    case sendFailed(String)
    /// Anything else: network failure, unexpected response shape, etc.
    case unexpected(String)

    var errorDescription: String? {
        switch self {
        case .notAuthenticated:
            return "You need to be signed in to send email. Please sign in and try again."
        case .notConfigured:
            return "Email sending isn't set up yet — ask your admin to configure it."
        case .invalidRequest(let message):
            return message
        case .sendFailed(let message):
            return "Couldn't send the email: \(message)"
        case .unexpected(let message):
            return "Something went wrong sending the email: \(message)"
        }
    }
}

enum EmailService {
    private static let functionName = "send-field-report-email"

    /// Sends `docxData` as an email attachment to `recipients` via the backend Edge Function.
    /// - Parameters:
    ///   - docxData: the generated .docx file bytes.
    ///   - fileName: attachment file name, e.g. "Field Report FR-002.docx".
    ///   - recipients: one or more destination email addresses.
    ///   - subject: email subject line.
    ///   - message: optional plain-text note; the backend supplies a default if nil/blank.
    static func sendReportEmail(
        docxData: Data,
        fileName: String,
        recipients: [String],
        subject: String,
        message: String? = nil
    ) async throws {
        guard AuthService.shared.currentUserID != nil else {
            throw EmailServiceError.notAuthenticated
        }

        let trimmedRecipients = recipients
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        guard !trimmedRecipients.isEmpty else {
            throw EmailServiceError.invalidRequest("Enter at least one recipient email address.")
        }

        let trimmedMessage = message?.trimmingCharacters(in: .whitespacesAndNewlines)
        let requestBody = SendReportEmailRequest(
            fileBase64: docxData.base64EncodedString(),
            fileName: fileName,
            recipients: trimmedRecipients,
            subject: subject,
            message: (trimmedMessage?.isEmpty ?? true) ? nil : trimmedMessage
        )

        do {
            let response: SendReportEmailResponse = try await SupabaseManager.client.functions.invoke(
                functionName,
                options: FunctionInvokeOptions(body: requestBody)
            )
            guard response.success else {
                throw EmailServiceError.sendFailed("The email service reported failure without a message.")
            }
        } catch let error as EmailServiceError {
            throw error
        } catch FunctionsError.httpError(let code, let data) {
            throw mapHTTPError(code: code, data: data)
        } catch {
            throw EmailServiceError.unexpected(error.localizedDescription)
        }
    }

    private static func mapHTTPError(code: Int, data: Data) -> EmailServiceError {
        let message = (try? JSONDecoder().decode(EdgeFunctionErrorBody.self, from: data))?.error
            ?? String(data: data, encoding: .utf8)
            ?? "Unknown error (HTTP \(code))."

        if code == 401 {
            return .notAuthenticated
        }
        if code == 500 && message.localizedCaseInsensitiveContains("not configured") {
            return .notConfigured(message)
        }
        if (400...499).contains(code) {
            return .invalidRequest(message)
        }
        return .sendFailed(message)
    }
}

private struct SendReportEmailRequest: Encodable {
    let fileBase64: String
    let fileName: String
    let recipients: [String]
    let subject: String
    let message: String?
}

private struct SendReportEmailResponse: Decodable {
    let success: Bool
    let id: String?
    let recipients: [String]?
}

private struct EdgeFunctionErrorBody: Decodable {
    let error: String
}
