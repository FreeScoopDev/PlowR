### Fixed
- A place exactly on the equator or the prime meridian now counts as having a
  pin everywhere. Some screens checked one coordinate, or wanted both to be
  something other than 0, so such a stop could be left off the route's map or
  framed wrong, go by its address in Navigate, not offer Waze, or have Move
  Pin and Street View turned off. Nobody has reported it: the point is one
  rule (`AddressPin.exists`, and `RouteStop.hasPin`) instead of three.
