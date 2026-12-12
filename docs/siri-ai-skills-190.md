# Native Siri AI skills (#190)

MealPlan now ships five advisory App Skills in `Skills.skillsbundle`: planning meals, preparing grocery lists, using leftovers, saving and planning recipes, and cooking a recipe. They orchestrate the existing App Intents and entities; they do not require the MCP server and do not replace Shortcuts or Spotlight.

Authorization, household scope, purchase restrictions, duplicate detection, review, confirmation, and persistence errors remain enforced by the app intents and domain services. Skill text is not a security boundary.

The bundle is available to the app target on the supported iOS/macOS 26+ deployment targets. Siri AI app-skills invocation is an Apple Intelligence developer-preview capability and requires a supported physical device or internal TestFlight build. Vary phrasing, ambiguity, foreground/background state, cancellations, view-only households, recipe review, grocery regeneration, and multi-meal confirmation. Record physical-device results and any SDK/client limitations in issue #144.
