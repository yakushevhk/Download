# Release Process

This document is for maintainers.

## Versioning

SwiftLoad currently uses simple semantic versions:

- patch — fixes and small refinements;
- minor — user-visible features;
- major — breaking architectural or compatibility changes.

Update both values in `project.yml`:

```yaml
MARKETING_VERSION: "0.7.1"
CURRENT_PROJECT_VERSION: "10"
```

`CURRENT_PROJECT_VERSION` should increase monotonically.

## Release checklist

1. Update `CHANGELOG.md`.
2. Update documentation and screenshots when UI or packaging changed.
3. Run the full test suite:

   ```sh
   ./scripts/test.sh
   ```

4. Build release artifacts:

   ```sh
   ./scripts/package.sh
   ```

5. Validate artifacts:

   ```sh
   hdiutil verify dist/SwiftLoad-0.7.1.dmg
   unzip -t dist/SwiftLoad-macOS.zip
   codesign --verify --deep --strict dist/SwiftLoad.app
   ```

6. Mount the DMG and visually inspect icon, background, `Applications` link and window layout.
7. Launch the packaged app once from `dist/` and perform a smoke test.
8. Commit the release changes with a clean working tree.
9. Tag and push:

   ```sh
   git tag v0.7.1
   git push origin main --tags
   ```

10. Create a GitHub Release with:
    - `dist/SwiftLoad-0.7.1.dmg`;
    - `dist/SwiftLoad-macOS.zip`;
    - `dist/SwiftLoad-0.7.1-SHA256SUMS.txt`;
    - SHA-256 hashes in the release notes;
    - gatekeeper/signing caveat and external dependency notes.

## Hash generation

```sh
shasum -a 256 dist/SwiftLoad-0.7.1.dmg dist/SwiftLoad-macOS.zip
```

## Signing caveat

Current public artifacts are ad-hoc signed and not notarized. If a developer certificate and notarization credentials become available, do not commit them to the repository; use local keychain or CI secrets.
