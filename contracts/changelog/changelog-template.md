# GitHub release notes template

Start with the product and the release state. Use one summary paragraph,
then one row per effect. Repeat the table for each populated section.
These are examples of the wording and layout for a draft.

```markdown
# Harbor · Unreleased

> **Draft** · These changes are under review.

## Summary

Save a map before leaving coverage. Your team can keep adding notes offline and review conflicting edits when the connection returns.

## All changes

### Features · Offline trips

| Area | What changes for you |
| --- | --- |
| **Offline maps** | Draw a rectangle to save an area. The size estimate updates as you move the edges. |
| **Field notes** | Add notes and photos without a signal. The outbox shows which ones your team can see. |

### Fixes

| Area | What changes for you |
| --- | --- |
| **Photo uploads** | Retrying an interrupted upload leaves a single copy of each photo. |
```

Name the feature in the first column. Lead with what the reader can do
or rely on. Mention a condition or limit only if it changes the outcome.
Use **Upgrading** for an action the reader needs to take. When several
packages supply one workflow, describe the workflow once. Use a product
component in the title or theme when it matters to the reader.

Keep the private table short. Its public row number identifies the exact
line in the public file. Resolve the full hash and qualification in the
separate evidence record. Never append this table to public Markdown.
