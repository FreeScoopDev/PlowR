### Internal
- The QA pre-pass's `delete-account` check and the Delete Everything UI test scroll down to Delete Everything before tapping it. The new Back Up to a File First row pushed it below the bottom of the screen, where a list hasn't built it yet, so both failed with "Nothing to tap named Delete Everything" (found by the 2.1.1 release rehearsal). The app is unchanged.
