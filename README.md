# IPASigner Studio

On-device IPA signer and Info.plist modifier for iPhone/iPad (iOS 16+, SwiftUI).

## Features
- **Certificates:** import a `.p12` + password (validated with `SecPKCS12Import`, OpenSSL fallback), shows Common Name, Team ID and expiry; password stored in the iOS Keychain. Import `.mobileprovision` profiles: name, App ID, Team ID, type, expiry, device count, entitlements, and which of your certificates it contains.
- **Library:** import `.ipa` files from Files (extracted with ZIPFoundation). Shows icon, name, bundle ID, version, build, minimum iOS, PlugIns, Watch apps, frameworks, FairPlay status and a full Info.plist browser.
- **Modify & Sign:** display name, bundle ID (extensions follow), version, build, minimum iOS, new icon from Photos or Files, Files-app access (`UIFileSharingEnabled`), `UISupportsDocumentBrowser`, remove `UISupportedDevices`, strip PlugIns / Watch, add/edit/remove custom string or bool Info.plist keys.
- **Real on-device signing:** bundled [zsign](https://github.com/zhlynn/zsign) (MIT) + OpenSSL embeds the profile, writes entitlements (wildcards resolved) and signs every Mach-O, then repackages the IPA and opens the Share Sheet. Without a certificate it exports a modified IPA ready for signing elsewhere.

Not included, by design: in-app purchase / premium unlocking, DRM removal, tweak or location-spoofing injection. FairPlay-encrypted App Store apps are refused.

## Build
GitHub Actions (`macos-15`): XcodeGen → `xcodebuild archive` Release for iphoneos with `CODE_SIGNING_ALLOWED=NO` → bundle checks → native zsign smoke test → `IPASignerStudio-unsigned.ipa` artifact.

## Licenses
zsign: MIT © zhlynn (Native/zsign). minizip: zlib license (Shared/CMiniZip). OpenSSL: Apache 2.0 (krzyzanowskim/OpenSSL-Package). ZIPFoundation: MIT © Thomas Zoechling.
