# FA Tools — Start Here

This is the root of the Xcode project. Open **`FA Tools.xcodeproj`** in this folder to get started — that's the entry point.

## Layout

```
ios/FA Tools/              <- you are here (Xcode project root)
├── FA Tools.xcodeproj     <- open this in Xcode
├── FA Tools/              <- app source (Models, Services, Features, Design, Docx, Resources)
├── SETUP.md               <- package dependencies, signing, known risk areas, test pass
└── README.md              <- this file
```

Two folders live at the repo root, *outside* this Xcode project, but are still part of the app's backend:

```
<repo root>/
├── ios/FA Tools/          <- this Xcode project
├── supabase/               <- backend infra: SQL migrations + edge functions, deployed via the Supabase CLI
│                              (not compiled into the app — the app talks to the already-deployed
│                              Supabase project over HTTPS; see Services/SupabaseManager.swift for the URL/key)
└── reference/              <- the original .docx template + reference screenshots used to build the export feature
```

The app connects to Supabase using a hardcoded project URL + publishable key in
`FA Tools/Services/SupabaseManager.swift`. The `supabase/` folder's location relative to the
Xcode project doesn't matter at build or run time — it's only used when you run `supabase` CLI
commands to push migrations or deploy functions to that same backend project.

For build setup, signing, and what to test first, see **`SETUP.md`**.
