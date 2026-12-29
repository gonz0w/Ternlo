# Working on Ternlo

1. Read [project startup](PROJECT.md#start-here), the [pinned method](.agent-temper/METHOD.md#start-here) and the [GitHub profile](.agent-temper/profiles/github.md). Check the [source record](.agent-temper/SOURCE.md) and [adoption issue](https://github.com/gonz0w/Ternlo/issues/1) when changing policy.
2. Read the selected issue, its comments and any existing PR before editing. Follow the [workflow reading paths](.agent-temper/docs/reference/workflow.md#find-the-guidance-for-your-next-step). GitHub owns all live work. Leave continuation there.
3. Apply [strict test-first](.agent-temper/profiles/strict-test-first.md) and the [delivery gates](PROJECT.md#verification). Check the [repository map](CONTRIBUTING.md#find-the-change) for examples and focused tests.
4. Protect the lab. Never clean compiler/_build as a unit. Keep private data, credentials, local paths and machine images out of Git and public reports. See [storage and recovery](PROJECT.md#storage-and-recovery).
5. Follow [integration authority](PROJECT.md#review-and-integration). A separate reviewer examines the final candidate. Stop the affected action and ask the owner when required policy is missing or conflicting.
