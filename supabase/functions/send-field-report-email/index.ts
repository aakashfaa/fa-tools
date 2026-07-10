// supabase/functions/send-field-report-email/index.ts
//
// Sends a generated Field Report .docx to arbitrary recipient(s) via the
// Resend transactional email API. This exists alongside (not instead of) the
// iOS app's native Mail-compose "send to myself" flow (see
// Features/Export/MailComposeView.swift): that flow needs no backend and
// always addresses the signed-in user's own inbox. This function is for
// dispatching directly to a client/contractor's address without the field
// worker's device needing Mail configured or the recipient needing the
// sender's inbox involved.
//
// Auth: deployed with verify_jwt = true, so the Supabase platform gateway
// already rejects any request without a valid user JWT in the Authorization
// header before this code runs (see
// https://supabase.com/docs/guides/functions/auth-headers). The explicit
// getUser() check below is defense-in-depth (in case verify_jwt is ever
// toggled off) and also gives us the caller's email for the Reply-To header.
//
// Provider: Resend (https://api.resend.com/emails). The API key is read from
// the RESEND_API_KEY project secret - never hardcoded. If it isn't set yet
// (expected on first deploy, before an admin has provisioned Resend), this
// returns a clear 500 JSON error instead of crashing.
//
// Request body (application/json, sent via supabase-swift's
// `functions.invoke("send-field-report-email", options: FunctionInvokeOptions(body: ...))`):
//   {
//     "fileBase64": "<base64-encoded .docx bytes>",
//     "fileName": "Field Report FR-002.docx",
//     "recipients": ["client@example.com", "contractor@example.com"],
//     "subject": "Field Report FR-002 - 123 Main St",
//     "message": "Optional plain-text note. Falls back to a default if omitted."
//   }
// `recipients` may also be sent as a single string; it's normalized to an array.
//
// Response:
//   200 { "success": true, "id": "<resend-message-id>", "recipients": [...] }
//   400 { "error": "<validation message>" }              - bad/missing fields
//   401 { "error": "<auth message>" }                     - not authenticated
//   500 { "error": "RESEND_API_KEY is not configured. ..." } - provider not set up
//   502 { "error": "Failed to send email: <provider message>" } - Resend rejected the send
//   500 { "error": "<unexpected error message>" }         - anything else

import { createClient } from "npm:@supabase/supabase-js@2";

const corsHeaders = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Headers":
    "authorization, x-client-info, apikey, content-type",
};

interface SendReportEmailRequestBody {
  fileBase64?: string;
  fileName?: string;
  recipients?: string[] | string;
  subject?: string;
  message?: string;
}

function jsonResponse(body: unknown, status: number): Response {
  return new Response(JSON.stringify(body), {
    status,
    headers: { ...corsHeaders, "Content-Type": "application/json" },
  });
}

/// Supabase's default env vars have moved from SUPABASE_ANON_KEY to a JSON
/// dictionary SUPABASE_PUBLISHABLE_KEYS; support both so this keeps working
/// across project generations. See
/// https://supabase.com/docs/guides/functions/secrets#default-secrets
function getPublishableKey(): string | null {
  const keysJson = Deno.env.get("SUPABASE_PUBLISHABLE_KEYS");
  if (keysJson) {
    try {
      const parsed = JSON.parse(keysJson);
      if (parsed?.default) return parsed.default as string;
    } catch {
      // fall through to legacy var
    }
  }
  return Deno.env.get("SUPABASE_ANON_KEY") ?? null;
}

const EMAIL_PATTERN = /^[^\s@]+@[^\s@]+\.[^\s@]+$/;

Deno.serve(async (req: Request) => {
  if (req.method === "OPTIONS") {
    return new Response("ok", { headers: corsHeaders });
  }

  if (req.method !== "POST") {
    return jsonResponse({ error: "Method not allowed. Use POST." }, 405);
  }

  // --- Auth check (defense-in-depth; the platform verify_jwt check already
  // enforces this before this code runs) ---
  const authHeader = req.headers.get("Authorization");
  if (!authHeader) {
    return jsonResponse(
      { error: "Missing Authorization header. Sign in and try again." },
      401,
    );
  }

  const supabaseUrl = Deno.env.get("SUPABASE_URL");
  const publishableKey = getPublishableKey();
  if (!supabaseUrl || !publishableKey) {
    return jsonResponse(
      { error: "Server misconfiguration: Supabase environment is incomplete." },
      500,
    );
  }

  const supabaseClient = createClient(supabaseUrl, publishableKey, {
    global: { headers: { Authorization: authHeader } },
  });

  const token = authHeader.replace("Bearer ", "");
  const { data: userData, error: userError } = await supabaseClient.auth
    .getUser(token);
  if (userError || !userData?.user) {
    return jsonResponse(
      { error: "Not authenticated. Sign in and try again." },
      401,
    );
  }

  // --- Parse and validate request body ---
  let body: SendReportEmailRequestBody;
  try {
    body = await req.json();
  } catch {
    return jsonResponse({ error: "Invalid JSON request body." }, 400);
  }

  const { fileBase64, fileName, subject } = body;
  const recipients = Array.isArray(body.recipients)
    ? body.recipients
    : typeof body.recipients === "string"
    ? [body.recipients]
    : [];

  if (!fileBase64 || typeof fileBase64 !== "string") {
    return jsonResponse({ error: "Missing required field: fileBase64." }, 400);
  }
  if (!fileName || typeof fileName !== "string") {
    return jsonResponse({ error: "Missing required field: fileName." }, 400);
  }
  if (!subject || typeof subject !== "string") {
    return jsonResponse({ error: "Missing required field: subject." }, 400);
  }
  if (recipients.length === 0) {
    return jsonResponse(
      { error: "At least one recipient email address is required." },
      400,
    );
  }
  const trimmedRecipients = recipients.map((r) => `${r}`.trim());
  const invalidRecipients = trimmedRecipients.filter(
    (r) => !EMAIL_PATTERN.test(r),
  );
  if (invalidRecipients.length > 0) {
    return jsonResponse(
      { error: `Invalid recipient email address(es): ${invalidRecipients.join(", ")}` },
      400,
    );
  }

  // --- Resend configuration ---
  const resendApiKey = Deno.env.get("RESEND_API_KEY");
  if (!resendApiKey) {
    return jsonResponse(
      {
        error:
          "RESEND_API_KEY is not configured. Run: supabase secrets set RESEND_API_KEY=your_resend_api_key",
      },
      500,
    );
  }

  // Sending domain/address - must be a domain verified in the Resend
  // dashboard for real recipients. Defaults to Resend's sandbox sender,
  // which only delivers to the Resend account owner's own address, so an
  // admin should set this once a domain is verified.
  const fromAddress = Deno.env.get("RESEND_FROM_EMAIL") ??
    "FA Tools <onboarding@resend.dev>";

  const messageBody = body.message?.trim()
    ? body.message.trim()
    : "Attached is a field report generated by FA Tools.";

  const replyTo = userData.user.email ?? undefined;

  try {
    const resendResponse = await fetch("https://api.resend.com/emails", {
      method: "POST",
      headers: {
        "Authorization": `Bearer ${resendApiKey}`,
        "Content-Type": "application/json",
      },
      body: JSON.stringify({
        from: fromAddress,
        to: trimmedRecipients,
        ...(replyTo ? { reply_to: replyTo } : {}),
        subject,
        text: messageBody,
        attachments: [
          {
            filename: fileName,
            content: fileBase64,
            content_type:
              "application/vnd.openxmlformats-officedocument.wordprocessingml.document",
          },
        ],
      }),
    });

    const resendData = await resendResponse.json().catch(() => null);

    if (!resendResponse.ok) {
      const providerMessage =
        (resendData && (resendData.message ?? resendData.error)) ??
          `Resend API returned status ${resendResponse.status}.`;
      return jsonResponse(
        { error: `Failed to send email: ${providerMessage}` },
        502,
      );
    }

    return jsonResponse(
      { success: true, id: resendData?.id ?? null, recipients: trimmedRecipients },
      200,
    );
  } catch (err) {
    return jsonResponse(
      {
        error: `Unexpected error contacting the email provider: ${
          (err as Error).message
        }`,
      },
      500,
    );
  }
});
