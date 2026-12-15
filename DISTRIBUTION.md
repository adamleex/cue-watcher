# Distribution

Use a DMG for drag-and-drop installation; use GitHub Releases for binaries and the repository for source. The full local-runtime package is Apple Silicon only and includes Whisper small, so it is substantially larger than the native app alone.

## Current test package

The current local certificate is not an Apple Developer ID. Code-signature integrity checks passing does not mean Gatekeeper will trust a download on another Mac. Label this package as an unnotarized test build. Do not ship the private signing key or ask recipients to import the developer's local certificate.

## Public release checklist

1. Build the native app and self-contained runtime; preserve component license files.
2. Sign nested Mach-O binaries inside-out using a Developer ID Application identity, hardened runtime, timestamps, and only necessary entitlements. Validate Python/MLX compatibility with these settings.
3. Sign the outer application. Inspect `codesign --verify --deep --strict` and test a clean user account.
4. Submit the app archive or DMG using `xcrun notarytool submit ... --keychain-profile <profile> --wait` with credentials stored in Keychain.
5. Staple and validate the returned notarization ticket. Assess with `spctl --assess --type execute` for the app and Gatekeeper's downloaded-artifact flow on a clean Mac.
6. Publish the DMG and SHA-256 checksum in a GitHub Release with supported macOS/architecture, permission needs, and test limitations.

This repository does not contain Developer ID credentials, a notarization submission, or a claim of notarization. Moving from the local certificate to a Developer ID identity can require a one-time permission renewal; subsequent updates must preserve that identity.

## Model/runtime assets

Do not commit `dist/`, `build/`, `.venv/`, model weights, certificates, API tokens, or meeting data to git. Distribute installable binaries as release assets and let users download optional models through the app.
