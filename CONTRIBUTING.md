# Contributing

## Build and test

```bash
swift build
swift test
./scripts/build-app.sh && open dist/AIUsage.app
```

- `Sources/AIUsageCore` holds parsing, aggregation and pricing. It has no UI dependency and is what the tests cover.
- `Sources/AIUsage` is the menu bar app.
- UI strings are written in English in code. Korean translations are in `Resources/ko.lproj/Localizable.strings`; add a line there for every new string.

## Adding a provider

1. **Find where the tool records token counts.** A provider is only worth adding if the tool writes per-request token counts to local files. Do not read credential files.
2. **Add its location to `ProviderPaths`** (`Sources/AIUsageCore/ProviderPaths.swift`), including any environment variable the tool honors.
3. **Write a parser** that turns one log file (or line) into `UsageEntry` values. Each entry needs:
   - `key`: stable across re-reads and across files, so a request copied into another file counts once
   - `timestamp`, `model`, `tokens`
   - `project` (working directory) and `reportedCost` when the log has them
4. **Implement `UsageProvider`.** For JSONL or JSON files, reuse `FileEntryCache`; `PiProvider.swift` is the shortest example. Count lines that look like usage records but fail to decode in `malformedLines`, so users can tell when a log format changed.
5. **Register it** in `UsageProviders.all` and add its id to `AppSettings.providerIDs`.
6. **Add prices** for its models to `Pricing.swift` if they are missing.
7. **Add tests** with a fixture copied from a real log. Remove prompt and response text from the fixture and keep only the fields the parser reads.

## Updating prices

Edit `Sources/AIUsageCore/Pricing.swift` and note the date and source in the comment. Matching is by longest model-ID prefix, so list `-pro`, `-mini` and similar variants explicitly when their price differs from the base model.

## Releasing

1. Tag the commit: `git tag v1.2.3 && git push origin v1.2.3`.
2. The `release` workflow builds a universal app, attaches `AIUsage.zip` and a generated `aiusage.rb` cask to the GitHub release.
3. Copy `aiusage.rb` into the `Casks` directory of the Homebrew tap repository.
