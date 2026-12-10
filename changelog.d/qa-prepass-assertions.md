### Internal
- A second audit of the QA pre-pass (the app broken on purpose, one break
  per check) found three places where a check read as a guard and wasn't.
  `invoice-totals` now opens the paid invoice's Payments sheet and expects
  its total, paid amount and a zero balance. `dark-mode` and `large-text`
  expect Start Route and Complete Stop to be on screen, uncovered and big
  enough to tap; colour and clipped text are still for whoever reads the
  screenshots. `delete-account`'s relaunch step no longer asserts
  anything: a simulator build shows sign-in whether or not the saved
  sign-in was removed, which a unit test covers instead.
