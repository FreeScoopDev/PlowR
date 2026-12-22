### Internal
- Two crew tests no longer fail now and then on CI. They brought the app to the front once to start a second try at a leave still owed, and when that landed a moment before the first try had ended, the app rightly ignored it and the test waited for nothing. They now keep bringing the app to the front until the leave clears. Tests only: the app is unchanged.
