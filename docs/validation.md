# Meals: Validation guide

## First checks

Run recipe-import fixtures and check a compact view, iPad and Mac. Signed household CloudKit/Watch and permission flows are separate device checks.

- Discover schemes with `xcodebuild -list -project 'MealPlan.xcodeproj'` on macOS, then build/test the actual affected scheme and destination. Treat a generic compile as different from a device test.
- Checked-in schemes: [MealPlan](../MealPlan.xcodeproj/xcshareddata/xcschemes/MealPlan.xcscheme), [MealPlanShareExtension](../MealPlan.xcodeproj/xcshareddata/xcschemes/MealPlanShareExtension.xcscheme), [MealPlanWatch](../MealPlan.xcodeproj/xcshareddata/xcschemes/MealPlanWatch.xcscheme), [MealPlanWidgets](../MealPlan.xcodeproj/xcshareddata/xcschemes/MealPlanWidgets.xcscheme).

## Record results

For app or host changes, record the commit, toolchain, scheme/configuration, OS/device, the path tested and whether it passed. Test a representative permission/denial or offline path when the change crosses that boundary. Consider compact width, resizing, VoiceOver, keyboard and localization as appropriate to the surface. Mark simulator-only, unsigned and synthetic checks separately; do not report real hardware, paid transactions or production services as verified unless tested.
