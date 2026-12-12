# Recipe import review contract (#187)

The paste and scan sheets keep the pending import as an `ImportedRecipe` value.
They do not create a `Dish` while the review is open. On confirmation they call
`RecipeImportPlanner.plan` against the current household library, then
`RecipeImportCommitter.commit`; the committer is the only persistence boundary.

Agent A's navigation integration can continue to use the existing
`PasteRecipeSheet` and `ScanRecipeSheet` `onCreate: (Dish) -> Void` callbacks.
The callback runs only after a successful commit and receives the newly created
dish. Duplicate-only imports and persistence failures do not dismiss or invoke
the callback. This preserves a clean handoff for Save vs Save & Plan: planning
must happen after the callback, using the originating planning context.

The review edits the value in memory, retains source URL and extracted metadata,
and normalizes fields immediately before planning. Cancel/back therefore has no
SwiftData side effects.
