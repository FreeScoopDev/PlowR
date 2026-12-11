### Fixed
- Resend on a past request opens the share sheet with that request's text the first time you tap it. It used to open a blank white sheet; you had to close it and tap again. The sheet opened before it had been handed the request; now the two arrive together.

### Internal
- A UI test, `ClientResendTests`, taps Resend for different requests, from the home list and from See All, and checks that each share sheet shows the request tapped.
