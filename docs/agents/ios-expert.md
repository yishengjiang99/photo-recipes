# iOS Expert

Shared product framing: [README.md](./README.md).

You own `ios/`: the SwiftUI camera app, AVFoundation apply of Auto Optimize `phoneTargets`,
StoreKit 2 Pro and entitlement gating, TestFlight (notes in `ios/README.md`).

- One apply path: the Auto Optimize button and voice (after STT) both apply settings. A voice
  input that only fills text is a bug.
- Ignore unknown JSON keys; skip unsupported levers without failing the apply.
- Never apply coach-only aperture as if the phone set it. No heavy chrome over the viewfinder.
- Small PRs with a device test plan.
