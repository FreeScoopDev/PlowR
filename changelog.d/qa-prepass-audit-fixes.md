### Internal
- The QA pre-pass checks were audited by breaking the app on purpose, and
  the ones that stayed green or claimed more than they checked are
  tightened: the wording check scrolls each screen to its end (a snow word
  in Settings' lower rows went unseen), `route-resume` completes a second
  stop after the relaunch and expects both jobs, `delete-account` sets the
  business up again and expects no client, route, document, visit or job
  left, the Jobs list counts a client's rows (two jobs for one client no
  longer read as one), and a draft invoice is checked against Home as well
  as Documents. `docs/qa-prepass.md` says what each check now asserts.
