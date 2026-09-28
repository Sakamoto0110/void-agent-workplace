# Sample review output contract

Both agents may use different review procedures. Durable review handoffs use
the complete `void.multi-agent-record/1` documentation shape, constrained by
`schemas/documentation-record.schema.json` in this profile: authoringContract
is `sample.review-output/1` and mode is `review`. Pass this trusted schema as
DocumentationSchemaPath to the shared record read/write functions. Referenced
finding artifacts retain their own path, evidence, severity, and conclusion;
they are not additional fields in the coordination record.
