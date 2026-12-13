# Meals: Platform support

**Repository type:** Native app.

The main project includes iPhone/iPad, macOS and visionOS settings, plus a separate Watch app. Confirm the selected scheme, extension limitations and shipping scope independently.

## Build settings observed in source

These are values found in checked-in configurations, not a release matrix. They can differ by target/configuration. Use the actual build settings for the app, extension, package or test under change.

- [project.pbxproj](../MealPlan.xcodeproj/project.pbxproj): `SDKROOT = auto`, `SUPPORTED_PLATFORMS = "iphoneos iphonesimulator macosx xros xrsimulator"`, `TARGETED_DEVICE_FAMILY = "1,2,7"`, `SDKROOT = watchos`, `SUPPORTED_PLATFORMS = "watchos watchsimulator"`, `TARGETED_DEVICE_FAMILY = 4`, `SDKROOT = iphoneos`, `SUPPORTED_PLATFORMS = "iphoneos iphonesimulator"`, `TARGETED_DEVICE_FAMILY = "1,2"`, `SUPPORTED_PLATFORMS = "iphoneos iphonesimulator macosx"`, `IPHONEOS_DEPLOYMENT_TARGET = 26.0`, `MACOSX_DEPLOYMENT_TARGET = 26.0`, `XROS_DEPLOYMENT_TARGET = 26.0`, `WATCHOS_DEPLOYMENT_TARGET = 26.0`.

## Source of truth

- [project.pbxproj](../MealPlan.xcodeproj/project.pbxproj)
- [MealPlan (No Paywall).xcscheme](../MealPlan.xcodeproj/xcshareddata/xcschemes/MealPlan%20(No%20Paywall).xcscheme)
- [MealPlan.xcscheme](../MealPlan.xcodeproj/xcshareddata/xcschemes/MealPlan.xcscheme)
- [MealPlanShareExtension.xcscheme](../MealPlan.xcodeproj/xcshareddata/xcschemes/MealPlanShareExtension.xcscheme)
- [MealPlanWatch.xcscheme](../MealPlan.xcodeproj/xcshareddata/xcschemes/MealPlanWatch.xcscheme)
- [MealPlanWidgets.xcscheme](../MealPlan.xcodeproj/xcshareddata/xcschemes/MealPlanWidgets.xcscheme)
- [README.md](../README.md)

Do not raise or lower minimum versions, add device families, or imply shipping support as part of a documentation-only change. Gate newer APIs by availability when needed and test a fallback on the oldest supported destination. Only mark an integration supported after checking the relevant target and runtime.
