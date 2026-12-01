### Added
- The evening storm alert can now arrive without opening PlowR: PlowR asks iOS to refresh the forecast in the background (iOS decides when, at most every few hours), works out the storm and schedules the alert, as Home does. It was only scheduled when Home appeared, so a storm forecast while PlowR was closed went unannounced.

### Changed
- Home, the Schedule, the storm card and the evening weather alert now use one forecast for the business's service area: the middle of its active clients' map pins, or the business address when no client has a pin, or the phone's location (only if already allowed). Before, each screen asked for the weather near the phone on its own, so the storm card and alert followed wherever the phone happened to be. The route screen still shows the weather where the crew is.
- Weather now says how old it is ("as of 6:40 PM"), and when it couldn't be updated says so ("Couldn't update · as of …", or "Weather unavailable") with a tap to try again. Before, a failed update just left the old weather, or nothing, with no sign.
- The last weather is kept on the device, so Home shows it offline (never once it's a day old). Delete Account & Data removes it.
- The Schedule no longer asks for location permission to show the weather.

### Fixed
- Tapping the weather on Home opens the Weather app. It did nothing: PlowR wasn't allowed to check for the Weather app.
- Saving a property's zones no longer waits on the slope lookup: the zones are saved at once and the slopes filled in after. A slow or stuck lookup could hold Save indefinitely; each lookup now gives up after 10 seconds, and the client's page says "Slope not checked for 2 areas" when it couldn't finish. A client's work order says "slope not checked" for such an area instead of nothing.

### Internal
- One `WeatherStore` keeps the weather per place (reused for 20 minutes, asks for the same place shared), with one WeatherKit request for current conditions and the forecast instead of two.
