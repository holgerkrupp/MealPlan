# Meals: Integration definitions

Recipe import, the share extension, widgets, the Watch companion and household CloudKit sharing have separate boundaries. Use a local StoreKit configuration for purchase tests.

## Capability evidence

These are declarations, not proof of provisioning, runtime success, App Review approval or production availability.

- [MealPlan-macOS.entitlements](../MealPlan/MealPlan-macOS.entitlements)
- [MealPlan.entitlements](../MealPlan/MealPlan.entitlements)
- [MealPlanShareExtension.entitlements](../MealPlanShareExtension/MealPlanShareExtension.entitlements)
- [MealPlanWatch.entitlements](../MealPlanWatch/MealPlanWatch.entitlements)
- [MealPlanWidgets.entitlements](../MealPlanWidgets/MealPlanWidgets.entitlements)

Observed entitlement keys include `com.apple.developer.aps-environment`, `com.apple.developer.icloud-services`, `com.apple.developer.ubiquity-kvstore-identifier`, `com.apple.security.app-sandbox`, `com.apple.security.application-groups`, `com.apple.security.device.audio-input`, `com.apple.security.files.user-selected.read-write`, `com.apple.security.network.client`, `com.apple.security.network.server`, `com.apple.security.personal-information.calendars`, `com.apple.security.personal-information.location`, `aps-environment`.

## Existing integration contracts

- [agentic.md](../agentic.md)

## Definition required for a new integration

Record the user entry point; supported target and build type; input/output and data owner; permissions, secrets and retention; whether the action reads or writes; denial, offline and cancellation behavior; and an automated and real-device or service validation step as applicable. Never place secrets or personal fixture data in documentation. Treat App Intents, Shortcuts, MCP, widgets, Handoff and deep links as opt-in work, not requirements or enabled features.
