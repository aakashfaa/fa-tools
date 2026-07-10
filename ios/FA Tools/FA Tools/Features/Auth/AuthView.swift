//
//  AuthView.swift
//  FA Tools
//

import SwiftUI

struct AuthView: View {
    private let auth = AuthService.shared

    @State private var isSigningUp = false
    @State private var fullName = ""
    @State private var email = ""
    @State private var password = ""
    @State private var isSubmitting = false
    @State private var errorMessage: String?

    var body: some View {
        ScrollView {
            VStack(spacing: 24) {
                header

                VStack(spacing: 16) {
                    if isSigningUp {
                        labeledField(label: "FULL NAME", text: $fullName, textContentType: .name)
                    }
                    labeledField(label: "EMAIL", text: $email, textContentType: .emailAddress, keyboard: .emailAddress)
                    labeledSecureField(label: "PASSWORD", text: $password)

                    if let errorMessage {
                        Text(errorMessage)
                            .font(FATextStyle.caption)
                            .foregroundStyle(FAColor.destructive)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }

                    Button {
                        Task { await submit() }
                    } label: {
                        if isSubmitting {
                            ProgressView().tint(.white)
                        } else {
                            Text(isSigningUp ? "Create Account" : "Sign In")
                        }
                    }
                    .buttonStyle(FAPrimaryButtonStyle())
                    .disabled(isSubmitting || email.isEmpty || password.isEmpty || (isSigningUp && fullName.isEmpty))

                    Button {
                        withAnimation { isSigningUp.toggle() }
                        errorMessage = nil
                    } label: {
                        Text(isSigningUp ? "Already have an account? Sign In" : "New here? Create an Account")
                            .font(FATextStyle.caption)
                            .foregroundStyle(FAColor.midGray)
                    }
                }
                .padding(20)
                .background(FAColor.white)
                .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .stroke(FAColor.borderGray, lineWidth: 1)
                )
                .padding(.horizontal, 24)
            }
            .padding(.top, 80)
        }
        .background(FAColor.appBackground.ignoresSafeArea())
        .scrollDismissesKeyboard(.interactively)
    }

    private var header: some View {
        VStack(spacing: 6) {
            Text("FINEGOLD ALEXANDER")
                .font(FAFont.montserrat(20, .extrabold))
                .foregroundStyle(FAColor.logoOrange)
            Text("ARCHITECTS")
                .font(FAFont.montserrat(14, .medium))
                .foregroundStyle(FAColor.midGray)
                .tracking(2)
            Text("Field Reports")
                .font(FATextStyle.screenTitle)
                .foregroundStyle(FAColor.navy)
                .padding(.top, 16)
        }
    }

    private func labeledField(
        label: String,
        text: Binding<String>,
        textContentType: UITextContentType? = nil,
        keyboard: UIKeyboardType = .default
    ) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(label).font(FATextStyle.label).foregroundStyle(FAColor.midGray)
            TextField("", text: text)
                .textContentType(textContentType)
                .keyboardType(keyboard)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .faaFieldStyle()
        }
    }

    private func labeledSecureField(label: String, text: Binding<String>) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(label).font(FATextStyle.label).foregroundStyle(FAColor.midGray)
            SecureField("", text: text)
                .textContentType(isSigningUp ? .newPassword : .password)
                .faaFieldStyle()
        }
    }

    private func submit() async {
        errorMessage = nil
        isSubmitting = true
        defer { isSubmitting = false }
        do {
            if isSigningUp {
                try await auth.signUp(email: email, password: password, fullName: fullName)
            } else {
                try await auth.signIn(email: email, password: password)
            }
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}

#Preview {
    AuthView()
}
