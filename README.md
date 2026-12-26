# BluShell

Unofficial documentation and PowerShell wrapper of the BluOS Web/REST API,
served by multi-room music devices from Bluesound, NAD and others. The main
objective with the PowerShell wrapper is to have a test bench for exploring the
features of the API, not an extremely robust and efficient interface.

BluOS is an advanced operating system and music management software
(<https://bluos.io>). It is used in products from several brands:

- Bluesound, an award-winning wireless hi-res sound system
  (<https://www.bluesound.com>).
- NAD, in several of their amplifiers, receivers and streamers
  (<https://nadelectronics.com/pages/bluos>). See also [NAD
  devices](#nad-devices).
- Others, such as DALI and Monitor Audio.

Lenbrook is the company behind BluOS, Bluesound and NAD. The official app and
API documentation are the same for all brands, and can be downloaded from both
[bluos.io](https://bluos.io/downloads/) and
[bluesound.com](https://www.bluesound.com/pages/downloads).

Note that several of the services integrated into BluOS, such as Tidal, have their
own APIs that can be used directly instead of (or in addition to) via the integrated
API in BluOS. For Tidal, see
[tidalshell](https://github.com/albertony/tidalshell) - my PowerShell wrapper for
the Tidal API.

## Disclaimer

Most of the information here was found by reverse engineering the BluOS
Controller desktop application. Since then an [official API
documentation](#official-api-documentation) has been published. The information
here has been compared with version 1.7 of it, from April 2025, but there may
still be discrepancies. More about [sources](#sources) at the end.

Some details are taken from the official documentation, from the code of the
official desktop application (version 4.18.1), or from other projects, and have
not been tested on a player. In most cases this is mentioned in the text.

## BluOS API

The BluOS devices serve a REST API on port number 11000. Most operations can be
performed with HTTP Get requests, some very few require HTTP Post. Responses are
XML.

The encoding is UTF-8, which is specified in the XML declaration, but often not
in the `Content-Type` header. PowerShell before version 7.4, including Windows
PowerShell, then assumes ISO-8859-1, and gets special characters wrong. See
`Blu-Invoke` in [BluShell.ps1](BluShell.ps1) for how to handle it in all
versions.

A failed request is often answered with HTTP status 200, and an `error` element
instead of the normal content. The message is either directly in the element,
e.g. `<error>no collection</error>`, or in a child element `message`, sometimes
followed by `detail`. Requests that do not exist are answered with status 404.

Devices with more than one player use a separate port number for each of them.
According to the official documentation this is only NAD CI 580, where the four
players use port 11000, 11010, 11020 and 11030.

On port 80 there is a basic web user interface, and some operations must be done
with HTTP requests to this Web API instead of the REST API. In newer versions
some of the pages have been replaced by a web app, which builds its pages from
[/Settings](#settings) in the REST API, while others are still there, e.g.
[/diag](#diag). This was seen on PULSE FLEX 2i and PULSE FLEX (P130) in December
2026.

In newer versions some requests are redirected to other ports, so a client must
follow redirects. In version 4.18.26, [/Settings](#settings) is redirected to
port 11001, and requests for the local library to port 11004, for example
[/Songs](#artists-albums-and-songs) to `/library/v1/Songs`. The official app
also uses /redirectToCp, which redirects to the page on port 80 that is
specified in parameter `href`, for example `/diagnostics`.

The IP address of the devices can be found in the official app, under settings
and Diagnostics, or by [discovery](#discovery).

Basic PowerShell example:

```powershell
Invoke-RestMethod -Uri 192.168.0.123:11000/Status | Select-Object -ExpandProperty status
```

When describing the details below, all operations are HTTP Get requests against
the REST API unless specifically stated otherwise.

### Discovery

According to the official documentation, there are two ways to find the players
on the local network:

- mDNS (also known as Bonjour or Zeroconf), where players are announced as
  service `_musc._tcp`. The additional players of a device with more than one,
  such as NAD CI 580, are announced as `_musp._tcp`, and the secondary player
  (slave) in a pair as `_musz._tcp`. This is also the way to find the port
  number of each of them.
- Lenbrook Service Discovery Protocol (LSDP), which uses broadcast on UDP port
  11430, and was made for networks where the multicast traffic of mDNS does not
  work. Players broadcast an announcement about once every minute, and respond
  to queries. The packet format is described in the official documentation.

### Long polling

Requests [/Status](#status), [/SyncStatus](#syncstatus) and [/Volume](#volume)
support 'long polling', keeping the request open until there is something new to
report. This is controlled by two optional parameters:

- `timeout` : Integer value which defines the maximum number of seconds to wait.
- `etag` : The value of attribute `etag` from the previous response, which is an
  [HTTP entity tag](https://en.wikipedia.org/wiki/HTTP_ETag). The request is
  kept open until the response is different from the previous one (using the
  etag for comparison), or until the timeout has been reached.

PowerShell example which gets the current status, and then waits up to 100
seconds for it to change:

```powershell
$Status = (Invoke-RestMethod -Uri '192.168.0.123:11000/Status').status
$Status = (Invoke-RestMethod -Uri "192.168.0.123:11000/Status?timeout=100&etag=$($Status.etag)").status
```

Repeat the last line to keep following the changes.

The official documentation has some rules for clients:

- Without long polling, send at most one request every 30 seconds.
- With long polling, wait at least one second before repeating a request, even
  if the previous one returned immediately.
- Recommended timeout is 100 seconds for /Status and 180 seconds for
  /SyncStatus.

The official desktop application uses shorter timeouts: 15 seconds for /Status
and 10 seconds for /SyncStatus. It does not send "If-None-Match" headers, which
is what is normally used together with entity tags. Tidal does use them, and it
is implemented in [tidalshell](https://github.com/albertony/tidalshell).

## Player status

### /Status

Gives the current status of the player. This is called frequently by the
official applications to keep it up to date with any changes from other
controllers.

When players are [grouped](#player-groups), the primary player is the main
player in the group. The secondary players are attached to the primary player.
/Status response of the secondary players are copies of that of the primary
player.

This request supports [long polling](#long-polling). [/SyncStatus](#syncstatus)
should be polled if only the name, volume and grouping status of a player is of
interest. /Status should be polled if current playback status is needed.

Some of the most useful elements in the response, according to the official
documentation:

- `state` : One of `play`, `pause`, `stop`, `stream`, `connecting`, etc. There
  is no difference between `play` and `stream`.
- `title1`, `title2` and `title3` : The lines of text to show in a user
  interface. These should be used instead of `name`, `artist` and `album`. For
  showing only two lines, there may also be a `twoline_title1` and
  `twoline_title2`.
- `secs` and `totlen` : Current position and total length, in seconds. Long
  polling does not return when only the position changes, so clients must count
  the seconds themselves.
- `canSeek` : Value is 1 if the position can be changed with [/Play](#play).
- `streamUrl` : If present, the play queue is not the source of what is
  currently playing. This means that `song`, `shuffle` and `repeat` have no
  relevance, and that `actions` must be used to skip, see [/Action](#action).
- `song` : The position of the current item in the play queue.
- `pid`, `prid` and `syncStat` : Identifies the current version of the response
  from [/Playlist](#playlist), [/Presets](#presets) and
  [/SyncStatus](#syncstatus), which only have to be requested again when the
  value has changed.
- `quality` : Either `cd`, `hd`, `dolbyAudio`, `mqa`, `mqaAuthored` or a number
  which is the approximate bitrate. More details are in `streamFormat`.
- `volume`, `db`, `mute`, `muteVolume` and `muteDb` : See [/Volume](#volume).
- `groupName` and `groupVolume` : Only for the primary player in a group.
- `sleep` : Number of minutes left of the [/Sleep](#sleep) timer.
- `alarmsecondsremaining` : If playback was started by an alarm, the number of
  seconds before it stops.
- `battery` : For players with a battery pack, with attributes `level` (percent)
  and `charging` (1 if charging).

Sample [response](Samples/Status.xml),
[response when stopped](Samples/Status_Stopped.xml),
[response when paused](Samples/Status_Paused.xml),
[response when playing](Samples/Status_Playing.xml).

### /SyncStatus

Used in combination with [/Status](#status) to keep multiple controllers synchronized.

The synchronization is based on the number in attribute `syncStat`, which
changes each time something else in the response changes. The same number is
included in the response from /Status. This means that it is normally enough to
use [long polling](#long-polling) on /Status, and then only request /SyncStatus
when the number has changed. The exception is the volume of secondary players in
a group. Their /Status is a copy from the primary player, so to follow the
volume of each of them one has to use long polling on their /SyncStatus.

Some of the most useful parts of the response:

- `id`, `mac`, `brand` and `class` : Information about the player, where `id` is
  the address and port number.
- `name` : The name of the player, also known as the room name, see
  [/Name](#name).
- `model` and `modelName` : The model number and the name of the product, e.g.
  `P125` and "PULSE FLEX 2i".
- `version` : The BluOS version, e.g. `4.18.18`. Not included in older versions.
- `schemaVersion` : The schema version of the software, see
  [/Settings](#settings).
- `volume`, `db`, `mute`, `muteVolume` and `muteDb` : See [/Volume](#volume).
- `initialized` : Value is `false` if the player must be set up with the
  official app before use.
- `group`, `zone`, `slave`, `master` and others : The group that the player is
  in, and which role it has there, see [group information](#group-information).
- `zoneOptions` : The channel modes that can be used in [/AddSlave](#addslave).
- `externalSource` : The inputs that can be used in
  [/ExternalSource](#externalsource).
- `audioPresetUrl` : Only present if the player has listening modes, see
  [/audioPreset](#audiopreset).

Sample [response](Samples/SyncStatus.xml).

### /Version and /GitVersion

/GitVersion returns the BluOS version number, e.g. `4.18.26`. Newer versions
also include it in attribute `version` of the response from
[/SyncStatus](#syncstatus). The official app uses /GitVersion when the version
is not known from the [discovery](#discovery).

/Version returns something else: In BluOS version 4.18.26 it is `v0.5.51`, and
in version 4.8.7 it was `4.8.6`. It is probably the version of an internal
component, such as the one that handles these requests, but that is a guess.

## Playback

### /Play

Without parameters it will resume playback from the current position of the play
queue or the latest stream. According to the official documentation this works
when playback is paused, but not when it is stopped.

Optional parameter `id` can be set to an integer identifying the item number in
the play queue to start playback from, where 0 is the first item.

Optional parameter `seek` can be set to an integer representing number of
seconds into the current track to start playback from. It can be combined with
`id`. This is only possible when `canSeek` is 1 in the response from
[/Status](#status).

Optional parameter `url` can be set directly to a stream url to play. This can
be any streamable media url, such as an mp3 file, or it can be an "internal" url
identifier used in BluOS, e.g. `Capture:bluez:bluetooth` or
`Tidal:radio:track/43781115` (the latter from the trackstationid attribute of
/Songs response from Tidal service), see [Internal urls](#internal-urls). The
value must be URL encoded.

Together with `url` there can also be parameters `title` and `image`, with the
name and the image address of a radio station. They are not mentioned in the
official documentation, but players include them in attribute `playURL` of radio
stations in the response from [/Browse](#browse).

The [response](Samples/Play.xml) indicates the resulting state, which is also
reported by [/Status](#status). On success the state should be `play`, or
`stream` which means the same.

#### Additional notes regarding url playback

Playing a custom stream url can also be done via the TuneIn service, by adding
it as a "Custom Station", see [/RadioAddPreset](#radioaddpreset). Then the
stream url will be saved and can be added as a favorite, assigned to a preset
etc. In the official app this is the only supported method for playing custom
streams: "TuneIn Custom Stations replaces the option in BluOS 1.20.x and earlier
versions to enter a custom URL in the Configure Player Menu."
(<https://support1.bluesound.com/hc/en-us/articles/217463777-Save-an-Internet-Stream-as-a-Custom-Station-in-TuneIn>)
The `url` parameter is included in the official API documentation, though.

In addition to the REST API method for playing url, the Web interface also has
support for it. On http://<device_address>/playurl there is an interactive input
form for entering an url, and it can be triggered programmatically by sending a
HTTP Post request with parameter `url` containing the stream URL.

#### Selecting an input

Inputs such as Bluetooth, optical and HDMI are also started with this request.
According to the official documentation there are different ways to do it:

- Parameter `url`, set to attribute `URL` of the input in the response from
  [/RadioBrowse](#radiobrowse) with `service=Capture`. This is the only way to
  select an input on a BluOS hub.
- Parameter `inputTypeIndex`, set to the type of input and a number, for example
  `spdif-1` for the first optical input. The number starts from 1 for each type.
  The types are `spdif` (optical), `analog`, `coax`, `bluetooth`, `arc`, `earc`,
  `phono`, `computer`, `aesebu`, `balanced` and `microphone`. This requires BluOS
  version 4.2.0 or newer. The type is not always obvious, e.g. USB C is `spdif-2`
  on PULSE FLEX (P130). The value to use is in attribute `typeIndex` in the
  response from [/RadioBrowse](#radiobrowse).
- Parameter `inputIndex`, set to the number of the input in the response from
  [/Settings](#settings) with `id=capture`, starting from 1 and not counting
  Bluetooth. This is for BluOS versions newer than 3.8.0 and older than 4.2.0.

The last two can also select an input that is not active, and may be missing
from the /RadioBrowse response for that reason.

#### Internal urls

The "internal" urls of inputs and services are not the same on all players, and
some of them have changed between BluOS versions, so it is best to get them from
the player. For inputs and Spotify, use [/RadioBrowse](#radiobrowse) with
`service=Capture`. These are some examples, before URL encoding:

| Source         | Newer versions                             | Older versions                                              |
| -------------- | ------------------------------------------ | ----------------------------------------------------------- |
| Bluetooth      | `Capture:bluez:bluetooth`                  | `Capture:bluez:bluetooth`                                   |
| Optical        | `Capture:hw:soundspdif,0/1/25/2?id=input1` | `Capture:hw:1,0/1/25/2`                                     |
| USB C          | `Capture:hw:soundspdif,0/1/25/2?id=input2` | -                                                           |
| Spotify        | `Spotify:play`                             | `Capture:spotify:play`                                      |
| Radio Paradise | `RadioParadise:/0:20`                      | `RadioParadise:http://stream-tx3.radioparadise.com/aac-320` |

The newer ones are from PULSE FLEX (P130) in December 2026, and similar ones
have been seen on other players in 2022 or later. The older ones were seen
between 2017 and 2019. It has not been tested whether newer players still accept
the older ones.

- Optical depends on the model. The example in the official documentation has
  `imxspdif` instead of `soundspdif`, and so does NAD C 700, which also has
  `id=input2`.
- `Spotify:play` is also in the official documentation, but the code of the
  official app has another variant: `Spotify:spotify:play`.
- Radio Paradise is now a separate service with several channels. To list them,
  use [/RadioBrowse](#radiobrowse) with `service=RadioParadise`, or
  [/Browse](#browse) with parameter `key` set to `RadioParadise:`. The first
  number is the channel, and the second is the quality: `20` for MQA and `4` for
  CD quality. The url in the table is The Main Mix in MQA quality. The official
  documentation has an example of a preset with the same format:
  `RadioParadise:/42:4/Serenity`.

### /ExternalSource

Selects an input on amplifiers and receivers where BluOS is just one of the
sources. The inputs are listed by element `externalSource` in the response from
[/SyncStatus](#syncstatus), and parameter `id` must be set to the `id` of one of
them. The input with attribute `isBluos` set to `true` is BluOS itself.

When one of the other inputs is selected, element `streamUrl` in the response
from [/Status](#status) has the value `Capture:External`.

This request is not mentioned in the official documentation, but it is used by
the official app, and others have [tested it with a NAD
T 758](https://github.com/aunefyren/bluesound_alt/issues/13).

### /Pause

Without parameters it will suspend playback at the current position, if it is
currently playing. If an alarm is playing, the timeout of the alarm is canceled.

The [response](Samples/Pause.xml) indicates the resulting state, which is also
reported by [/Status](#status). On success the state should be `pause`.

Optional parameter `toggle` can be set to integer value 1 to toggle between play
and pause states. The response indicates the resulting state, which is also
reported by [/Status](#status). On success the state could be either
[`play`](Samples/Pause_Toggle1.xml) or [`pause`](Samples/Pause_Toggle2.xml).

### /Stop

Stop playback. The official app seems to only support play and pause as
interactive operations, not stop. When device is activated from "vacation mode"
it is in the stopped state. If an alarm is playing, the timeout of the alarm is
canceled.

The [response](Samples/Stop.xml) indicates the resulting state, which is also
reported by [/Status](#status). On success the state should be `stop`.

### /Skip

Moves playback to the next item in the current play queue, wrapping around to
first when currently at the last item. It does so regardless of the
[/Repeat](#repeat) setting. The [response](Samples/Skip.xml) contains the `id`
value of the moved to item.

This, and [/Back](#back), is for the play queue. When something else is playing,
which is when the response from [/Status](#status) has an element `streamUrl`,
then see [/Action](#action) instead.

### /Back

Moves playback to the previous item in the current play queue, wrapping around
to last when currently at the first item. The [response](Samples/Back.xml)
contains the `id` value of the moved to item. According to the official
documentation it will go back to the start of the current item instead, if that
has been playing for more than four seconds.

### /Action

Some radio stations and other streams support skip, back, love and ban, even if
they are not loaded into the play queue. The actions are listed by element
`actions` in the response from [/Status](#status). Attribute `url` contains the
request to send, for example `/Action?service=Slacker&skip=4799148`. If there is
no `url` then the action is not available. According to the official
documentation the url may be something else than /Action, so it should always be
used as it is.

### /Repeat

Without parameters the [response](Samples/Repeat.xml) returns the `id` of the
current play queue and the current state of the repeat option. Value is an integer
with the following meaning:

- `0` means repeat entire playqueue
- `1` means repeat current track
- `2` means no repeat

Optional parameter `state` can be specified to modify, with an integer value
indicating the repeat mode to set. The [response](Samples/Repeat_modify.xml) indicates
the resulting state.

The current state can be retrieved from the [/Status](#status) request as well.

### /Shuffle

Without parameters this does *not* (just) return the current state, but it turns
shuffle off! To get the current state without modifying one must fetch it from
the [/Status](#status) request.

The [response](Samples/Shuffle.xml) contains the `id` of the current play queue,
and the current state of the shuffle option (although the current state may not
be included when shuffle is off). Value is an integer with the following
meaning:

- `0` means off
- `1` means on

Optional parameter `state` can be specified to modify, with an integer value
indicating the shuffle mode to set. The [response](Samples/Shuffle_modify.xml)
indicates the resulting state.

Turning shuffle on replaces the play queue with a shuffled version of it. The
original version is kept, and restored when shuffle is turned off.

### /Volume

Without parameters the [response](Samples/Volume.xml) informs about the current
setting. Mainly current volume level in percent, but also the level in dB unit,
and information about configured volume offset in dB, and if muted.

Optional parameter `level` can be specified to set a new volume level, with an
integer value between 0 and 100 specifying the volume to set in percent (within
the configured available volume range for the player). ~~The
[response](Samples/Volume_modify-OLD.xml) when modifying does only contain the
changed setting in percent, not in dB unit as when just requesting the current
value.~~ The volume can also be set in dB scale to a value within the configured
available volume range for the player with parameter `abs_db`, alternatively
with parameter `db` and a relative value as a positive or negative number
(typical value 2) which works similar to classical volume up/down buttons. Both
can have decimals, e.g. `abs_db=-20.5` or `db=0.5`. The widest possible range
depends on the model, e.g. -90 to 0 dB for PULSE FLEX 2i and PULSE FLEX
(P130), -80 to 0 dB for NAD C 700 and -80 to 12 dB for NAD C 658. It can be
limited with `volumeLimits` in [/audiomodes](#audiomodes), and the default may
already be limited, e.g. to -65 to 0 dB for PULSE FLEX (P130). Both the widest
and the configured range are in the response from [/Settings](#settings) with
`id=audio`.

Mute can also be controlled using parameter `mute`, with value `1` to mute and
`0` to unmute. (In version 1.7 of the official documentation the description of
the parameter says the opposite, but the examples agree with this). When muted,
the response has attributes `muteVolume` and `muteDb` with the unmuted volume.

If the volume is configured as fixed, then the current volume is reported as
`-1`.

To control the volume for [player groups](#player-groups), you send the request
to the primary player device and can also include the parameter `tell_slaves`
set to value `1` if you want to control the volume for the entire group as a
whole, or `0` if not (default is `1` only for fixed groups). The value probably
only matters for standard groups, because the official app uses both `0` and `1`
to control a fixed group as a whole. The volume of a secondary player in a
standard group can be adjusted individually by sending the request to that
player, with `tell_slaves` set to `0`. In a fixed group it can be adjusted with
the separate [/SlaveVolume](#slavevolume) endpoint.

The current volume in percent (`volume`) and dB (`db`, previously `outlevel`)
can be retrieved from the [/SyncStatus](#syncstatus) and [/Status](#status)
requests as well. All three of them support [long polling](#long-polling).

### /Playlist

Without parameters the [response](Samples/Playlist.xml) describes the current
play queue. It is identified by a `name` and `id`, and a list of entries
(`song`) with increasing `id` starting from 0. The entry ids are referenced in
the response from the [/Skip](#skip) and [/Back](#back) requests. The playlist
id is also referenced from other requests working on the play queue, and it
seems to be an integer that is incremented whenever the playlist is changed. It
is also included as `pid` in the response from [/Status](#status), so that can
be used to detect changes.

Optional parameters `start` and/or `end` can be specified to return
an excerpt of the play queue. The values refer to `id` of playlist
entries, zero indexed, and the specified end is inclusive (`start=0&end=0`
will give a single, the first, item).

Optional parameter `length` can be set to value `1` to only get information
about the play queue itself, such as the number of items, and no list of
entries. The official documentation recommends to always use either this or
`start` and `end`, because the response can be very large.

### /Delete

According to the official documentation this removes an item from the current
play queue. Required parameter `id` identifies the item, as listed by
[/Playlist](#playlist). The response contains the same value in an element
`deleted`.

This request can also delete saved playlists, see [/Playlists](#playlists).

### /Move

According to the official documentation this moves an item within the current
play queue. Required parameters `old` and `new` are the current and the new
position of the item, as listed by [/Playlist](#playlist). The response contains
an element `moved`, with the value `moved`.

### /Clear

Empties the current play queue, and returns the same [response](Samples/Clear.xml)
as a request to [/Playlist](#playlist) would do: An empty `playlist` element but
an incremented `id`.

### /Save

Saves the current play queue as a new playlist. Required parameter `name`
specifies the playlist name.
Response on success contains an element `saved`, with a sub-element `entries`
containing the number of items in the saved playlist.

### /Add

Adding items to the current playqueue, and optionally start playback.

Optional argument `service` indicates where the item is located, e.g. `Tidal`,
or `LocalMusic` for the local library.

One or more additional arguments identify what to add:

- `file` : A single song. The value is `fn` from the response of
  [/Songs](#artists-albums-and-songs) or [/Playlist](#playlist), which is
  something like `Tidal:4918331` for streaming services and a file path for
  local music.
- `albumid`, `artistid` or `playlistid` : An item from a streaming service.
- `album` together with `artist` : An album from the local library.
- `artist`, `genre` or `composer` : Everything from the local library that
  belongs to it.
- `playlist` : The name of a playlist saved on the player, together with
  `service=BluOS`.

Optional argument `where` can be specified to indicate where in the queue to add
the new items. Possible values are `next` for after the current song,
`nextAlbum` for after the current song or album, and `last` for the end of the
queue.

Optional argument `playnow` can be set to value `1` to trigger playback, or `-1`
to only add to the queue.

Optional argument `clear` can be set to value `0` to keep the current contents
of the queue. Triggering playback without it normally replaces them.

Optional argument `shuffle` can be set to value `1` to shuffle the added items.

The following combinations are used in the official documentation:

| Action                     | Arguments                                       |
| -------------------------- | ----------------------------------------------- |
| Replace the queue and play | `playnow=1`                                     |
| Play now                   | `playnow=1&clear=0&shuffle=0&where=nextAlbum`   |
| Shuffle                    | `playnow=1&shuffle=1&where=nextAlbum`           |
| Add next                   | `playnow=-1&where=nextAlbum`                    |
| Add last                   | `playnow=-1&where=last`                         |

For example, to add an album from Tidal to the end of the queue:
`/Add?service=Tidal&albumid=4833787&playnow=-1&where=last`.

There is normally no need to put this together manually. The response from
[/Browse](#browse) has complete /Add requests for the items it lists.

### /Load

Replaces the play queue with a playlist, and starts playing it. Required
parameter `service` is the name of the service, and the playlist is identified
by one of these:

- `id` : A playlist from a streaming service, e.g. with `service=Tidal`.
- `name` : A playlist saved on the player, with `service=BluOS`.

The request is not described in the official documentation, but players return
it as the address of playlists: In attribute `url` in the response from
[/Presets](#presets), and in attribute `playURL` in the response from
[/Browse](#browse). It has not been tested directly, but the response is probably
the same as from [/Preset](#preset).

### /MovePlayback

Moves playback to another player, including the play queue and current position.
The request must be sent to the player that is currently playing. Parameters
`id` and `port` are the address and port number of the other player. This is
only possible when `canMovePlayback` is `true` in the response from
[/Status](#status).

The request is not mentioned in the official documentation, but it is used by
the official app and by [other projects](#other-projects).

## Presets

### /Presets

Returns list of all current presets. Players such as Bluesound Flex
have physical buttons for 5 presets, but the API supports configuring
up to 40 different presets that can be triggered with the /Preset
request (see below).

Attribute `prid` identifies the current version of the list. It is also included
in the response from [/Status](#status), so that can be used to detect changes.

Sample [response](Samples/Presets.xml).

### /Preset

Activates a preset (starts playback), identified by parameter `id`. According to
the official documentation the value can also be `+1` for the next preset, and
`-1` for the previous.

Sample [response for playlist preset](Samples/Preset_playlist.xml)
and [radio preset](Samples/Preset_radio.xml).

### /SetPreset

Without parameters it lists existing presets, identical to [/Presets](#presets).

To modify a preset the preset number must be specified in parameter `id`.
If no other parameters are specified it will remove any existing presets with
that identifier. To set a new preset the service must be specified in parameter
`service` (e.g. `Capture`, or `Tidal`), and the BluOS specific reference must
be specified in parameter `encoded_url` (for example for the preset to switch
active source to Bluetooth, the url is "Capture:bluez:bluetooth"). A preset
name must be specified in parameter `name`. Then there is an option to include
a volume level, so that activating the preset also changes the volume, then the
parameter `volume` must specify the volume in percent. There is also a
parameter `image`.

The official app has some differences from this in version 4.18.1: It does not
send `service` when setting a preset, but it sends `shuffle` with value `1` if
the preset should be shuffled. When removing a preset it also sends `delete`
with value `1`.

In newer versions there seems to be another way to add a preset. In version
4.18.26, the context menu of a radio station, see `contextMenuKey` in
[/Browse](#browse), contains a request where the address is in parameter `url`
instead of `encoded_url`, e.g. `TuneIn:s7016`. It also has `service`, `name` and
`image`, but no `id`. According to [other projects](#other-projects) the preset
then gets the first free number. This has not been tested.

In all variants the [response](Samples/Presets.xml) is the list of current
presets, as also returned by [/Presets](#presets).

## Navigation

### /Services

This seems to return a more or less complete description of the navigation
paths of all supported services in the user interface. A lot of API
details can be found by inspecting this!

There is one `service` element for each service, with a `menu` that describes
its part of the user interface. The interesting part is the `browseRequest`
element of each menu entry (`menuEntry`), because it describes the request that
gets the contents of it: Attribute `url` is the endpoint, e.g. /Albums, and each
child element `requestParameter` is a parameter, e.g. `category=new`. The `name`
of the service must be added as parameter `service`. Similarly, element
`requestItemParameter` is used for parameters with a value from the selected
item, such as `albumid`.

Optional parameter `schemaVersion` tells which version of the description the
client supports, the official app uses `35`. Elements with an attribute
`minimumSchemaVersion` or `maximumSchemaVersion` should be ignored by clients
that are outside of the range.

### /Browse

This can be used to browse the content of configured services (Tidal, Qobuz,
TuneIn, etc). The first call gets a list of menu items with 'browse keys' which
can be used in subsequent calls. Provided search keys can be used to search the
service that is being browsed.

Parameter `key` is set to the value of one of these attributes from the previous
response, and it must be URL encoded:

- `browseKey` : Gets the contents of an item.
- `nextKey` : Gets the next page, when there are more items than in the
  response.
- `parentKey` : Gets the level above.
- `searchKey` : Searches the service, with the search string in parameter `q`.
- `contextMenuKey` : Gets a list of actions for an item, such as "Add next" and
  "Favorite". Alternatively, optional parameter `withContextMenuItems` can be
  set to value `1` to include the actions for every item in the same response.

The format of the keys depends on the BluOS version, so always use the value
from a response from the same player. An example is the albums in a search
result: `/Albums?service=Qobuz&expr=miles` in older versions, and
`Tidal:Album/%2FAlbums%3Fexpr=abc&service=Tidal` in version 4.18.26, where a key
in the older format gives status 400.

When searching a music service, such as Tidal, the response is a menu with
artists, albums, songs and playlists, where `browseKey` gets the results. When
searching TuneIn, the response contains the results, grouped in `category`
elements. With parameter `q` but no `key`, the response is a menu with the
services that can be searched.

Other attributes contain a request that can be sent as it is:

- `playURL` : Plays the item, normally replacing the contents of the play queue.
- `autoplayURL` : Plays the item, and then continues with the subsequent items
  from the same album or similar.
- `actionURL` : Performs an action from the context menu.

If the request fails, the response is an `error` element with a `message`.

Samples:

[/Browse](Samples/Browse.xml)

[/Browse?key=Qobuz:](Samples/Browse-key.xml)

[/Browse?key=Qobuz:Search&q=miles](Samples/Browse-search.xml)

### /Playlists

Returns available playlists. Note [/Playlist](#playlist) (without ending s) is
similar, but not directly related as it returns the current play queue.

Without parameters it returns local device playlists, as if parameter `service`
is set to `LocalMusic`. Playlists from other services can be listed by setting
parameter `service`, e.g. to `Tidal`.

Sample [response](Samples/Playlists.xml) for the default service (`LocalMusic`),
and [response](Samples/Playlists_Tidal.xml) for service=Tidal.

At least for Tidal, the default is to return your personal playlists. Other
compiled playlists can be retrieved by adding various parameters:

- `category` : `new`, `recommended`, `local`, `FAVOURITES`
- `genre` : `Local`, `Pop`, `Rock`, etc (genreid of items returned by [/Genres](#genres)).
- `mood` : `relax`, `party`, `workout`, etc (genreid of items returned by [/Genres](#genres)
  with `category=moods`)
- `expr` : Search string.

Playlists can be created by [/Save](#save), [/AddToPlaylist](#addtoplaylist) etc..

To get the songs in a playlist use [/Songs](#artists-albums-and-songs), and to
play it use [/Add](#add). Playlists from streaming services are identified by
attribute `id`, which is the value to use in parameter `playlistid`. Playlists
saved on the player are identified by name, in parameter `playlist`. Another way
to play a playlist is [/Load](#load).

The following is not mentioned in the official documentation, but used by [other
projects](#other-projects) with BluOS version 4.18: Playlists saved on the
player are listed by setting parameter `service` to `BluOS`, and they can be
deleted with `/Delete?service=BluOS&name=<playlist name>`.

### /AddToPlaylist

Create (or modify) playlists.

Parameter `name` must be set with the name to save it as.
Parameter `service` identifies where to save the playlist, e.g. `LocalMusic` to
save it on the device. Parameters `sourceService` and `songid` identify the item
to add to the playlist. To add an entire album from the local library, use
parameters `album` and `artist` instead of `songid`.

Parameter `create` must be set to value `1` when creating a new playlist. It
must not be included when adding to an existing playlist, because then the
request is refused.

Playlists in streaming services have an id in addition to the name, which the
official app sends in parameter `playlistid` when adding to an existing
playlist. To find which playlists an item can be added to, it uses
/AddToPlaylistOptions with parameters `service` and `songid` or similar.

### /RadioBrowse

Used for browsing radio stations, but also for listing the inputs of the player.
Parameter `service` is the name of the service, default is `TuneIn`.

For radio stations, items with attribute `type` set to `link` are menus. To get
the contents, repeat the request with parameter `service` and the values of
attributes `key`, if there is one, and `URL` in parameters `key` and `url`.
Items with `type` set to `audio` can be played, by using the value of `URL` in
parameter `url` of [/Play](#play).

To search for radio stations, set parameter `expr` to the search string. The
results can be grouped in `category` elements, which is the case for TuneIn.
Service `Airable`, which is called Radio in the official app, also has parameter
`c` with value `station` or `podcast`.

To list the favorites in TuneIn, set parameter `url` to `presets`. Attribute
`preset_id` identifies each favorite, see [/AddFavourite and
/DeleteFavourite](#addfavourite-and-deletefavourite). The last item, with `type`
set to `form`, is for [adding a custom stream url](#radioaddpreset).

With `service=Capture` the response contains the inputs that are currently
available, such as Bluetooth and optical, and some other sources, such as
Spotify. They can also be played with [/Play](#play), using the value of `URL`,
which is [different](#internal-urls) between models and BluOS versions. In newer
versions there is also an attribute `typeIndex`, which can be used in parameter
`inputTypeIndex`. The inputs of a BluOS hub are listed by separate elements
`remoteitem`.

With `service=Alarms` the response contains the available sounds for
[alarms](#alarms). Most of them are menus, and some of the menus have their own
attribute `service`, e.g. `Capture` for the inputs. Then use that value in
parameter `service` to get the contents, instead of `Alarms`.

Note that the value of `URL` is already URL encoded.

Sample [default response](Samples/RadioBrowse.xml),
[service=Capture response](Samples/RadioBrowse_service_Capture.xml) (from 2019),
[service=TuneIn response](Samples/RadioBrowse_service_TuneIn.xml).

### /AddFavourite and /DeleteFavourite

Adds an item to the favorites of a service, or removes it. Parameter `service`
is the name of the service, and additional parameters identify the item. For
streaming services this is e.g. `albumid`. For the local library
(`service=LocalMusic`) it is `album` and `artist` for an album, `artist` for an
artist, and `fn` for a song.

For a radio station in TuneIn (`service=TuneIn`) it is `preset_id` when adding,
but `id` when removing. The value is the same, e.g. `s7016`. To add a custom
stream url, as a "Custom Station", it is `name` and `url` instead.

The favorites are listed by [/Artists, /Albums and
/Songs](#artists-albums-and-songs) with parameter `category` set to
`FAVOURITES`. For TuneIn they are listed by [/RadioBrowse](#radiobrowse) with
parameter `url` set to `presets`.

The official documentation includes /AddFavourite in an example. The parameters
for TuneIn are from the responses of players with version 4.18.26, and the rest
is from [other projects](#other-projects).

### /Genres

Lists the genres supported by a given service, default is the local player
but parameter `service` can be specified to see genres from other services
(such as Tidal).

Other service-specific parameters may be supported, e.g. Tidal supports
`category=moods` to get the categories of special "mood" playlists.

Sample [default response](Samples/Genres.xml),
[service=Tidal response](Samples/Genres_Tidal.xml).

### /Artists, /Albums and /Songs

For Tidal navigation the parameter `service` must be set to `Tidal`.
In addition one needs to specify one or more parameters for navigating
into the structure, similar to [/Playlists](#playlists):

- `category` : `new`, `rising`, `recommended`, `top`, `local`, `FAVOURITES`
- `genre` : `Local`, `Pop`, `Rock`, etc (genreid of items returned by [/Genres](#genres)).

For /Songs one can specify attribute `playlistid` to list all songs in a
specified playlist, or `albumid` to list all songs in an album. The songs in a
playlist saved on the player are listed by specifying its name in `playlist`.

To search, set parameter `expr` to the search string, for example
`/Albums?service=Tidal&expr=abc`. The same can be done with
[/Playlists](#playlists).

Parameters `start` and `end` can be used to get a specific part of a long list.
When the response does not contain everything, an element `nextlink` contains
the request for the next part.

The response has an element `art` for each artist, `album` for each album, and
`song` for each song.

### /Artwork

Redirects to the image file representing an item, such as an artist, album,
song, radio station. Parameter `service` is the name of the service, and the
item is identified by `songid`, `albumid`, `artistid` or `playlistid`. For the
local library (`service=LocalMusic`) it is `album` and `artist` for an album,
and `fn` for a song. According to the official documentation parameter
`followRedirects` can be set to value `1` to avoid the redirect.

There is normally no need to put this together manually, because `image` in
other responses, such as [/Status](#status) and [/Browse](#browse), is a
complete request. For radio stations it is normally the address of the image
file itself.

Sample [response](Samples/Artwork.xml) when there is no image.

### /Info

Gets a html page with a description of an artist, album or song.

Sample: [/Info?service=Qobuz&service=Qobuz&artistid=574073](Samples/Info.html)

Technical information about a song in the local library, such as the file
format, is available with
`/Info?service=LocalMusic&category=technical&filename=<path>`, where the path is
the value of `fn` from [/Songs](#artists-albums-and-songs). This is from [other
projects](#other-projects).

### /Search

This is not available in newer versions, e.g. in version 4.18.26 the response is
status 404, although [/Services](#services) may still list it. Instead, use
[/Artists, /Albums and /Songs](#artists-albums-and-songs) or
[/Playlists](#playlists) to search for one type at a time, or
[/Browse](#browse) to search any service.

In older versions, it performs a generic search for the string in parameter
`expr`. It will search local music by default, but to search other services add
parameter `service` (e.g. service=Tidal). The response contains search results,
grouped on artist, album and song.

Sample [default response](Samples/Search_expr_Bon.xml),
[service=Tidal response](Samples/Search_Tidal_expr_Bon.xml).

### /RadioSearch

This is not available in newer versions, e.g. in version 4.18.26 the response is
status 404. Instead, use [/RadioBrowse](#radiobrowse) with parameter `expr`.

In older versions, it searches for radio stations, using a similar syntax as
[/Search](#search): Parameter `expr` with the search string, and `service` to
identify the service - here TuneIn is the default service.

Sample [response](Samples/RadioSearch_expr_Bon.xml).

### /RadioPresets

This is not available in newer versions, e.g. in version 4.18.26 the response is
the error `unknown channel "presets"`. Instead, use [/RadioBrowse](#radiobrowse)
with parameter `url` set to `presets`.

In older versions, it lists the favorites from a radio service, grouped by
category. Parameter `service` is the name of the service, default is `TuneIn`.
The items can be played in the same way as items from
[/RadioBrowse](#radiobrowse). Note that this is something else than the
[/Presets](#presets) of the player.

Sample [default response](Samples/RadioPresets.xml),
[service=TuneIn](Samples/RadioPresets_TuneIn.xml).

### /RadioAddPreset

Adds a custom stream url to the favorites in TuneIn, as a "Custom Station". The
parameters are `name`, `url` and `service`, where the latter is set to `TuneIn`.
Afterwards it is one of the favorites listed by [/RadioBrowse](#radiobrowse).

In the official app this is a form in the TuneIn menu. In newer versions, e.g.
version 4.18.26, the form uses /AddFavourite instead, with the same parameters,
see [above](#addfavourite-and-deletefavourite). See also
[url playback](#additional-notes-regarding-url-playback).

### /RadioDeletePreset

Seems to be the opposite of [/RadioAddPreset](#radioaddpreset), but it is
unknown which parameters to use. It is not mentioned in the official
documentation, and not used by version 4.18.1 of the official app. Instead, use
[/DeleteFavourite](#addfavourite-and-deletefavourite).

## Alarms and sleep timer

### /Alarms

Without parameters the [response](Samples/Alarms.xml) lists all existing alarm
definitions. Parameter `tz` can be set to specify time zone, value is string
containing the "Olson" [time zone
name](https://en.wikipedia.org/wiki/List_of_tz_database_time_zones).

Alarms can be created by setting various parameters:

- `hour` : Hour of day as an integer.
- `minute` : Minutes of the hour as an integer.
- `days` : Repetition, specified as string with 7 binary values representing
  weekdays (SMTWTFS), "0000000" means no repetition, "1010000" means sundays
  and tuesdays.
- `duration` : Timeout in minutes before the alarm turns off automatically,
  0 means never. Official application supports between 15 minutes and 2 hours.
- `end` : Time of day to stop, on the format HHmm, e.g. `1730`. This is used
  instead of `duration` for a schedule, see below. Only supported if the
  response has attribute `supportsEndTime` with value `true`.
- `source` : The name of the alarm sound, e.g. "Current play queue or station".
  The available alarm sounds are listed by [/RadioBrowse](#radiobrowse) with
  `service=Alarms`, and this is the value of attribute `text`.
- `service` : The name of the service that the alarm sound is from. The official
  app only sends it if the alarm sound has attribute `service` in the list, and
  e.g. Spotify, Radio Paradise and the inputs do not.
- `url` : The address of the alarm sound, e.g. `Spotify:play`, from attribute
  `URL` in the list. This is the same kind of value as in
  [/SetPreset](#setpreset). It is not set, or has the value "undefined", when
  the alarm sound is the current play queue or station.
- `image` : The image to show for the alarm sound, e.g. "img/cover.png".
- `volume` : The alarm sound volume, in percent. The response also contains the
  same volume in decibel, as `voldb`.
- `fadein` : If the alarm sound should fade in, value is 0 or 1.
- `shuffle` : If the alarm sound should be shuffled, value is `true` or `false`.
- `useBackup` : Value is `true` or `false`, default is `true`. Most likely this
  is the fallback alarm that is used if the network is unavailable, mentioned in
  the description of alarms in the official app.
- `enable` : Value 1 for enabled and 0 for disabled.
- `tz` : The timezone name.

Since BluOS 4.16.6 from May 2026 there are two types, [alarms and
schedules](https://support.bluos.net/hc/en-us/articles/40472330038423-Creating-Alarms-and-Schedules).
An alarm is for waking up, and stops after a while. A schedule is for starting
and stopping music at set times. Both are created with the same request, and are
in the same list. The official app creates a schedule by setting `end` instead of
`duration`, and `useBackup` to `false`. Anything with `end` in the response is
shown as a schedule.

Response from creating alarms is the same as /Alarms; listing all current
alarms.

Alarms can be enabled and disabled by including parameter `id` identifying the
alarm entry, and then only parameter `enable`. The official app now supports
this.

Alarms can be modified by including parameter `id` identifying the alarm entry,
and then any of the above parameters that should be modified. Response is same
as /Alarms; listing all current alarms. If there is no alarm with that `id`, the
request is ignored, without an error message.

NOTE: Always include parameter `enable` when modifying an alarm. Without it the
alarm is enabled, even if it was disabled before.

Alarms can be deleted by including parameter `id` identifying the alarm entry and
then parameter `delete` with value 1. Response is same as /Alarms; listing all
current alarms.

### /Sleep

Sets the sleep timer, each request will cycle through the supported settings:
15, 30, 45, 60, 90 minutes, and off. Response is the new setting in number of
minutes, or empty if it is off. Current value can be found from [/Status](#status).

## Player groups

BluOS supports two kinds of groups:

- Standard group, where players can be added and removed at any time. In the
  official app this is done from the player drawer, either by clicking the `+`
  symbol on players to add them to the current player's group, or by clicking
  the "Group all" button. The group gets an auto-generated name as a combination
  of the individual names of the players, e.g. "Kitchen+Bedroom", or
  "Kitchen + 2" if there are more than two.
- Fixed group, where the players work together as a single player, and are also
  shown as one in the official app. It is created and deleted as a whole, so
  players cannot be added or removed later. In the official app this is done
  from the fixed groups menu, where you select the type of group, get help
  configuring it (e.g. pick which one is left and which is right in a stereo
  pair, by playing a sound on each of them), and also give it a custom name.

There are three types of fixed groups:

- Stereo Pair
- Home Theater Group
- Multi-Player Group, which acts similarly to a standard group

In the API a fixed group is called "zone", e.g. in the response from
[/SyncStatus](#syncstatus), while "group" can be either of the two kinds. The
official sources use different names for standard groups: The support articles
say standard grouping, or [standard multiroom
grouping](https://support.bluos.net/hc/en-us/articles/360044050794), as opposed
to [fixed
groups](https://support.bluos.net/hc/en-us/articles/360000220107-How-to-create-Fixed-Groups),
while the official documentation of the API says default player grouping.

A group has one primary player, also known as main or master, and one or many
secondary players, also known as slaves. The official documentation and app say
primary and secondary, while the API uses master and slave in the names of
requests, parameters and parts of the responses.

The primary player represents the group, and most requests need to be directed
to this, e.g. selecting the music source. But if such requests are sent to a
secondary player instead, then they will automatically be proxied to the primary
player.

Note that each device is normally only part of a single group at a time. The
exception is that a fixed group can be added to a standard group, as if it was a
single player. The official app then uses the address of the primary player in
the fixed group. According to the support article about fixed groups, a stereo
pair cannot be part of another fixed group. The official app has no option for
adding a standard group to another one, but the API does not prevent it, see
[/AddSlave](#addslave).

### Group information

The response from [/SyncStatus](#syncstatus) describes the group that the player
is in. There are several names in it:

- `name` : The name of the player itself, also known as the room name, see
  [/Name](#name).
- `modelName` : The name of the product. For the primary player in a fixed group
  it is the type of group instead, e.g. "Stereo Pair", and then only `model`
  tells which product it is.
- `group` : The name of the group, only for the primary player. A fixed group has
  this as well, but the official app only uses it as the name of a standard
  group, i.e. when there are `slave` elements.
- `zone` : The name of the fixed group, only for the primary player. The
  official app shows this instead of `name`.

For the primary player in a stereo pair, `name`, `group` and `zone` can all be
the same. If the pair is part of a standard group, then `group` is probably the
name of that group, and `zone` still the name of the pair. This has not been
tested, but it is how the official app uses them.

The following attributes and elements tell which role the player has. A player
that is not in a group has none of them.

| Kind of group  | Primary player                   | Secondary player                |
| -------------- | -------------------------------- | ------------------------------- |
| Standard group | `slave`                          | `master`                        |
| Fixed group    | `zoneController` and `zoneSlave` | `managedZoneSlave` and `master` |

- `slave` : One element for each secondary player in a standard group, with its
  address (`id`) and `port`, and in newer versions also `name` and `model`.
- `zoneSlave` : One element for each secondary player in a fixed group, with its
  address (`id`), `port`, `modelName`, `channelMode` and `channelName`.
  According to the code of the official app, a wireless subwoofer can also be
  one of them, with `channelMode` set to `subwoofer`.
- `master` : The address of the primary player, with attribute `port`.
- `zoneController` and `managedZoneSlave` : Attributes with value `true`.

Players in a fixed group also have some other attributes:

- `channelMode` : The channel of the player, e.g. `left`, where `channelName` is
  the name to show.
- `zoneUngroup` : The request for removing the group, see
  [/RemoveSlave](#removeslave). Only for the primary player.
- `pairSlaveOnly` : Value is `true` for the secondary player in a stereo pair.
  The official app does not let you select players that have this.

The information about fixed groups is from a stereo pair with version 4.18.26.
The official documentation has `zoneMaster` instead of `zoneController`, and an
attribute `zoneSlave` instead of `managedZoneSlave`. That is probably how it is
in older versions, since the official app has separate handling of fixed groups
from before version 3.16.

### /AddSlave

This request is sent to a device that should serve as the primary player
(master) in a group, and a secondary player (slave) must be specified with its
device address in parameter `slave`, or a comma-separated list of secondary
players in parameter `slaves`.

Optional parameter `port` is the port number of the secondary player, or `ports`
is a comma-separated list with one for each of them. It is only needed when it
is not the default 11000, e.g. for the additional players of NAD CI 580, but the
official app always includes it.

Optional parameter `group` can be specified to give the group a name,
by default it will be generated from the names of the devices.

The default is to create a standard group, or to add players to it if there
already is one. To create a fixed group you must also specify parameters
`channelMode` for the primary player and `slaveChannelMode` for the secondary
player. The latter is a comma-separated list, with one mode for each of them, if
there is more than one.

| Type of fixed group                         | `channelMode`     | `slaveChannelMode`      |
| ------------------------------------------- | ----------------- | ----------------------- |
| Stereo Pair                                 | `left` or `right` | `right` or `left`       |
| Home Theater Group with 1 secondary player  | `front`           | `side`                  |
| Home Theater Group with 2 secondary players | `front`           | `side_left,side_right`  |
| Multi-Player Group                          | `default`         | `default`, for each one |

Standard groups have implicit value `default` for both parameters, but the
official app only sends this value when it creates a fixed group. It also always
includes a name in `group` for fixed groups, and never for standard groups.

The result may not be what you expect when a player is already in a standard
group. This has been seen in version 4.16.22:

- Adding a secondary player moves it from its old group to the new one.
- Adding a primary player places its entire group inside the new one, until it
  is removed again. In the response from [/SyncStatus](#syncstatus) it then has
  both `slave` and `master` elements, but its own secondary players are not
  listed by the new primary player, and not shown in the official app.
- Sending the request to a secondary player adds nothing, and the response is an
  empty `addSlave` element.

A home theater group has one device in front, for example CINEMA, SOUNDBAR or
POWERNODE, and the official app always uses this as the primary player. All of
the front channels come from this device, i.e. left and right, and with some
models also center, so you cannot use separate devices for them. Then you can
use a pair of for example FLEX devices as rear left and right, or a single
device with speakers on both sides, for example POWERNODE. The support article
about [compatible
players](https://support.bluos.net/hc/en-us/articles/360043743094-What-players-are-compatible-with-Home-Theater-Grouping)
also tells which of them support 5 channels, and which support 4 because they
have no center.

For home theater you can also configure the listening position using parameter
`distance` for distance from your listening position to the primary, and
parameter `slaveDistance` for distance to the secondary, the latter a
comma-separated list if more than one secondary. Distances are in meters, and
may contain decimals, e.g. `1.2`. In the official app you can select a value
between 0 and 8 meters, and the default is `1.6`. It always includes both
parameters.

The channel modes supported by a player are listed by element `zoneOptions` in
its response from [/SyncStatus](#syncstatus). For example `left`, `right`,
`side_left` and `side_right` for PULSE FLEX 2i, and only `front` for PULSE
SOUNDBAR+.

The official app also uses this request to pair a wireless subwoofer with a
player, with parameter `slaveChannelMode` set to `subwoofer` and `pairSlave` set
to `1`. There you can only select players that have element `pairWithSub` in the
response from [/SyncStatus](#syncstatus).

The [response](Samples/AddSlave.xml) contains the address and port numbers
of slaves added. It can take some time before it is returned, the official app
waits up to 5 minutes.

### /SlaveVolume

Adjusts the volume of a secondary device in a fixed group, while the regular
[/Volume](#volume) endpoint controls the group as a whole. The request is sent
to the primary device, with parameter `slave`, and optionally `port`, for the
secondary device, and the same parameters as /Volume to specify the volume
value, such as `db`. Without any volume value, the response is the current
volume of the secondary device, with attributes `min`, `max` and `step`.

For a stereo pair this is the balance between the two devices. In the response
from [/Settings](#settings) with `id=audio` it is setting `db`, with display name
"Balance" and a value between `-10` and `10` in steps of 0.5. Attribute `url` is
this endpoint with the address and port number of the secondary device, e.g.
`/SlaveVolume?slave=192.168.0.124:11000`.

The official app does not use this for standard groups. There it sends
[/Volume](#volume) to each device instead.

### /RemoveSlave

Removes a device from a standard group, and the entire group when there is only
one device left in it. Required parameter `slave` or `slaves`, and
optional parameter `port` or `ports`. To remove an entire fixed group from a
standard group, the official app uses the address of the primary player in the
fixed group.

According to the official documentation the primary player can be removed as
well. If the group has three or more players, the remaining ones will form a new
group. This has been seen to fail with the error "Cannot move input source" when
the primary player was playing from one of its inputs. The official app sends
the request with parameter `force` set to `0`, and if it fails it asks for
confirmation and sends it again with value `1`.

The same request is used to delete a fixed group. The official app then
specifies all of the secondary players, by using the complete request from
attribute `zoneUngroup` in the response from [/SyncStatus](#syncstatus) for the
primary player, e.g. `/RemoveSlave?slaves=192.168.0.124&ports=11000`. That is
safer than using the addresses from the `zoneSlave` elements, which can include
a wireless subwoofer.

Because the request is the same for both kinds of groups, a stereo pair is split
up if the address is that of its secondary player.

The [response](Samples/RemoveSlave.xml) is the same as from
[/SyncStatus](#syncstatus). In newer versions, e.g. in version 4.16.22, it has
been seen to be from before the change, with the removed devices still included.
A new request to /SyncStatus shows the result after a second or two.

## Configuration

### /Name

Request with parameter `set` with the new name as the value will set the name of
the player - the "room name". This has been seen as an HTTP Post request, but
the official app uses an HTTP Get request in version 4.18.1.

### /Settings

Similar to [/Services](#services), this seems to return a more or less
complete description of the navigation paths of settings in the user interface.
A lot of API details can be found by inspecting this!

Adding parameter `expand` with value 1 adds more details.

Parameter `id` can be used to get a specific page, e.g. `audio`, `player`, or
`capture` for the inputs. A `menuGroup` element without any content is a separate
page, with its own `id`. The official app also sends parameter `schemaVersion`,
with value `35` in version 4.18.1. Others use the number that the player returns
from [/SyncStatus](#syncstatus).

Each `setting` element describes a setting and its current value. This is the
one for bass, with some of the attributes removed:

```xml
<setting name="eq-bass" displayName="Bass" class="range" value="0" url="/alsa_setting">
  <value min="-6" max="6" step="0.5" units="dB"/>
  <dependsOn name="eq-switch" value="ON"/>
</setting>
```

- `url` is the endpoint to use for changing the setting. If it is missing, then
  use the one from the `menuGroup` that the setting belongs to.
- `name` is the name of the parameter for the new value.
- `class` is the type of value: `boolean`, `list`, `range`, `dual-range` (two
  values separated by comma), `text` or `button`.
- `value` is the current value. The child elements with the same name describe
  the valid values. In a `list` attribute `name` is the value to use, and
  `displayName` is what to show in a user interface. Type `boolean` normally
  means `ON` and `OFF`.
- `dependsOn` means that the setting only applies when another setting has the
  specified value.

There is more than one way to send the new value. The official app sends an HTTP
Post request with a JSON object, e.g. `{"eq-bass": 1.5}`. Some of the [other
projects](#other-projects) send an HTTP Get request instead, with the value as a
regular parameter, e.g. `/alsa_setting?eq-bass=1.5`. The response is normally
empty, with status code 205 (Reset Content).

PowerShell example which lists all audio settings with their current value:

```powershell
$Settings = Invoke-RestMethod -Uri '192.168.0.123:11000/Settings?id=audio'
$Settings.SelectNodes('//setting') | ForEach-Object {
    '{0} = {1}' -f $_.GetAttribute('name'), $_.GetAttribute('value')
}
```

### /ui

Web API endpoint /ui has some internal information in different sub paths. In
newer versions this is what the official app uses to build most of its user
interface.

Endpoint /ui/Home with parameter `playnum` set to a player number value, e.g.
`1`, gives details similar to [/Settings](#settings). In newer versions it
contains what is shown on the home screen of the app, such as recently played
music and stations.

Endpoint /ui/Configuration lists the available screens, with the address of each
of them.

Endpoint /ui/Search with parameter `q` set to the search string is what the
official app uses for searching in newer versions.

Endpoint /ui/clearUsageHistory with parameter `queued` or `stations` set to `1`
clears the recently played music or stations. This is from
[bluos-companion](https://github.com/xperseguers/bluos-companion), and is not
used by the official app.

Endpoint /ui/reportServiceDuration takes parameter `playnum` set to a player
number value, e.g. `1`.

TODO: Still unknown what /ui/reportServiceDuration is for. It is not used by
version 4.18.1 of the official app.

The official app sends its requests for /ui to the REST API, and without
`playnum`. The player can then redirect them to the Web API, with `playnum`. The
app also sends HTTP headers `x-sovi-schema-version` and
`x-sovi-ui-schema-version` telling what it supports (`35` and `7` in
version 4.18.1).

### /audiomodes

Without parameters the [response](Samples/audiomodes.xml) indicates the current
value of all "audio mode" related settings. EDIT: Tested 21.04.2021 and did no
longer get current values, and in December 2026 the response was empty, but
changes can still be performed as described next. The current values are
available from [/Settings](#settings) instead, with parameter `id` set to `audio`
for most of them, and to `capture` for `bluetoothAutoplay`.

NOTE: The audio options vary depending on the model of the BluOS Player,
see the following [article](https://support.bluos.net/hc/en-us/articles/360036429314-Adjusting-Audio-Settings).

Changes can be performed using an HTTP Post request, with parameters specifying
the new value of any settings to change. According to the official documentation
an HTTP Get request can be used as well, e.g. `/audiomodes?bluetoothAutoplay=3`.

- `bluetoothAutoplay`, integer value:
  - `0` means manual
  - `1` means automatic
  - `2` means guest
  - `3` means off
- `channelMode`, which is not in the response from [/Settings](#settings) for
  players in a stereo pair, or for PULSE SOUNDBAR+
  - `default` (means mono output on a mono speaker like Flex, otherwise stereo
    output)
  - `left`
  - `right`
  - `mono` (only for players where the default is stereo output)
- `subwoofer`
  - `default` means off
  - `withsub` means on
- `volumeLimits`
  - Value is the decibel integer range separated by comma, e.g. `-90,0`. The
    difference must be at least 30 dB.
- `fixedVolume`, value `ON` or `OFF`
- `volume`
- `volMin`
- `volMax`
- `volMinDefault`
- `volMaxDefault`
- `volMinLimit`
- `volMaxLimit`
- `volRamp`
- `volRampDefault`
- `mqaDisable`, value `ON` or `OFF`, named "Digital Passthrough" in the official
  app
- `enableClockTrim`, value `ON` or `OFF`, named "Audio clock trim" in the
  official app
- `ears`, value `ON` or `OFF`, named "Stereo surround" in the official app
- `crossover`
- `canFixVolume`
- `replayGainMode`
  - `none`
  - `track`
  - `album`
  - `smart`
- `captureLatency`
- `captureAutoplay`

### /alsa_setting

A post request with parameter `reset` set to value `1` will reset all audio
settings to defaults.

This is also the endpoint for changing tone controls and some other audio
settings. Which of them are available depends on the model, see
[below](#settings-by-model). Use [/Settings](#settings) with `id=audio` to get
the available settings with their current value, and for alternative ways to
send the new value.

- `eq-switch` : Turns tone controls on or off, value is `ON` or `OFF`.
- `eq-bass` : Bass, value between `-6` and `6` dB in steps of 0.5.
- `eq-treble` : Treble, value between `-6` and `6` dB in steps of 0.5.
- `eq-balance` : Balance, value between `-7` and `7` in steps of 0.5.
- `eq-crossover` : Crossover frequency for subwoofer, value between `40` and
  `200` Hz in steps of 10.
- `eq-centre-trim` : Volume of the centre channel, value between `-10` and `10`
  in steps of 0.5. Seen on POWERNODE.
- `eq-dirac` : Selects Dirac Live filter, where value `0` is off. Seen on NAD
  C 3050 with BluOS module.
- `eq-frontrow` : [Front
  Row](https://support.bluos.net/hc/en-us/articles/360039052454-What-is-Front-Row-Audio),
  value is `ON` or `OFF`. Seen on PULSE FLEX (P130), and the article also mentions
  PULSE 2i, PULSE MINI 2i and PULSE M. According to the article it cannot be
  combined with tone controls.
- `eq-upmix`, `eq-virt`, `eq-vlamp` and `eq-excursion2` : Surround Upmixer,
  Virtualizer, Volume Leveler and Deep Bass, value is `ON` or `OFF`. Seen on
  PULSE SOUNDBAR+.
- `preset` : Listening mode, see [/audioPreset](#audiopreset) for more.

Bass and treble only apply when tone controls are turned on, except on PULSE
SOUNDBAR+ which does not have `eq-switch`. On NODE it is also required that
`mqaDisable` is `OFF`, see [/audiomodes](#audiomodes).

PowerShell example which turns on tone controls and sets bass to 3 dB:

```powershell
Invoke-RestMethod -Uri '192.168.0.123:11000/alsa_setting?eq-switch=ON'
Invoke-RestMethod -Uri '192.168.0.123:11000/alsa_setting?eq-bass=3'
```

This is not mentioned in the official documentation. It is based on what players
return from /Settings, and on [other projects](#other-projects) that change the
settings in this way.

#### Settings by model

The table shows what some players have returned from /Settings, mostly collected
from [other projects](#other-projects).

| Player                       | Tone controls | Listening mode                   |
| ---------------------------- | ------------- | -------------------------------- |
| NODE (N130)                  | Yes           | No                               |
| POWERNODE (N331)             | Yes           | `MUSIC`, `MOVIE`, `TV`           |
| PULSE FLEX 2i                | Yes           | No                               |
| PULSE FLEX (P130)            | Yes           | No                               |
| PULSE SOUNDBAR+              | Yes           | `off`, `music`, `movie`, `night` |
| NAD C 700                    | Yes           | No                               |
| NAD C 3050 with BluOS module | No            | No                               |

### /audioPreset

Returns the available listening modes, e.g. "Music" and "Movie", for players
that have them. These are the ones with an `audioPresetUrl` in the response from
[/SyncStatus](#syncstatus), which contains the address of this request.

The response is a `setting` element of the same kind as described in
[/Settings](#settings). The listening mode is changed by sending parameter
`preset` to the `url` of the setting, normally [/alsa_setting](#alsa_setting),
with the `name` of one of the listed values. For example
`/alsa_setting?preset=MOVIE` on POWERNODE. Note that the names are different on
other models. The same setting is also included in the audio settings from
[/Settings](#settings).

This is not mentioned in the official documentation, but it is used by the
official app. For the listening modes of NAD receivers, see
[below](#listening-mode-on-nad-receivers).

### /setting

Changes some other settings, most of them not related to audio. Use
[/Settings](#settings) with `id=player` to get the available settings with their
current value, and for how to send the new value.

- `ledbrightness` : Value is `default`, `dim` or `off`. Named "Indicator
  brightness" in the official app. In older versions this was a page in the web
  user interface, see [/ledbrightness](#ledbrightness).
- `amplifierStandby` : Value is `ON` or `OFF`. Named "Amplifier Standby" in the
  official app. This is a setting, and not a command for entering
  [standby](#standby).
- `lcd-brightness`, `auto-lcd-brightness`, `lcd-tempdisplay`,
  `lcd-volumedisplay` and `darkmode` : Settings for the display, seen on NAD
  C 700.
- `centre` : Value is `ON` or `OFF`. Centre channel, seen on POWERNODE. This is
  one of the audio settings, so use `id=audio`.
- `bluos_remote_enable` : Value is `ON` or `OFF`. Turns on control with the
  [Bluesound RC1
  remote](https://support.bluos.net/hc/en-us/articles/360039162273-Control-BluOS-Players-using-RC1-remote),
  named "BluOS Remote" in the official app. Use `id=bluos_remote` for this and
  the next one.
- `bluos_remote_channel` : The IR channel for the RC1 remote, value between `0`
  and `7`. The remote must be set to the same channel.

This is not mentioned in the official documentation. It is based on what players
return from /Settings.

### /BTDevices

Lists Bluetooth headphones that can be used with the player. This is for players
with an element `bluetoothOutput` in the response from
[/SyncStatus](#syncstatus). Each `device` in the response has an `id` and
`name`, and tells if it is `paired` and `connected`.

Optional parameter `refresh` with value `1` searches for new devices. Parameters
`connect` and `unpair` are set to the `id` of a device to connect to it or
remove it, and `disconnect` with value `1` disconnects from the current device.

This is not mentioned in the official documentation, but it is used by the
official app.

### /Reindex

Updates the index of the local music library. The progress can be followed by
element `indexing` in the response from [/Status](#status).

The network shares in the library are listed by Web API endpoint /Shares, and
changed by HTTP Post requests to /AddShare, with parameters `sharename`,
`username` and `password`, and /RemoveShare, with parameter `sharename`.

This is not mentioned in the official documentation, but it is used by the
official app.

### /ledbrightness

In newer versions the LED brightness is changed with [/setting](#setting) in the
REST API, and this page in the web user interface has been replaced by the web
app.

In older versions it is possible via the Web API. It is achieved by sending an
HTTP Post request with parameter `brightness` with string value which is one of:

- `default`
- `dim`
- `off`

### /ShowIRCodes

Lists the infrared (IR) codes that the player has [learned from other remote
controls](https://support.bluos.net/hc/en-us/articles/360039214453-Can-I-use-my-TV-remote-or-any-IR-remote-to-Control-BluOS-Players).
Each `code` in the [response](Samples/ShowIRCodes.xml) has a `key`, which is the
name of a function, e.g. `KEY_VOLUMEUP`, and a `value`, which is the IR code as
a hexadecimal number, e.g. `0x860e16`. The names, and the format of the codes,
are the same as in Linux. This means that some of the names say nothing about the
function, e.g. `KEY_F20` is "Optical Input".

The official app has this under "IR Learning", which is a page in the web user
interface: `http://<device_address>/triggercfg`, with parameters `noheader=1`
and `playnum=1`. The address is from [/Settings](#settings) with `id=ir_remote`.
In newer versions it opens the web app instead.

This is not mentioned in the official documentation, and not used by version
4.18.1 of the official app.

### /LastScanCode

Returns the last IR code that the player has received, as a decimal number in
element `lastscancode`. It can be from any remote control, also one that the
player does not use. For example, `65557` is `0x10015`, which is the power button
of a Sony TV.

PowerShell example which returns it as a hexadecimal number, the same as in
[/ShowIRCodes](#showircodes):

```powershell
$Code = (Invoke-RestMethod -Uri '192.168.0.123:11000/LastScanCode').lastscancode
'0x{0:x}' -f [long]$Code
```

This is not mentioned in the official documentation, and not used by version
4.18.1 of the official app.

### /Doorbell

Get request with parameter `play` set to integer 1 plays doorbell chimes. The
response tells if it is enabled (`enable`), the `volume`, and which sound is
used (`chime`).

### /upgrade

Checks if there is a new version of BluOS when parameter `upgrade` is set to
`check`. The response is an element `upgrade`, with attributes `available`,
`inProgress` and `version`, where the latter is the new version.

NOTE: With value `this` or `all` it starts the upgrade instead. While that is
running, the response from [/SyncStatus](#syncstatus) is an element
`UpgradeStatusStage1` or `UpgradeStatusStage2`.

This is not mentioned in the official documentation, but it is used by the
official app and by [other projects](#other-projects). The app also opens a page
in the web user interface, `http://<device_address>/upgrade`, with parameter
`noheader=1`.

### /reboot

Rebooting the player device is possible via the Web API, not the REST API.
Using the basic web interface, `http://<device_address>/reboot` will give you
an interactive user interface with buttons Yes and No. Parameter `noheader=1`
can be added for an even more minimalistic and stand-alone web interface,
without the navigation menu on top. Sending a HTTP Post request with
parameter `yes` triggers the actual reboot, so you can use this from a
non-interactive script etc.

### /diag

The Web interface supplies an internal diagnostics log, which can be retrieved
with an HTTP Get request with parameter `print` set to integer 1
(`http://<device_address>/diag?print=1`). Here you can dig into a huge amount of
technical details, including details from the linux operating system (process
list, mount points, logs).

The log also contains most of the requests that the player receives, with the
address of the sender, so it can be used to find out what the official app does.
/Status and /SyncStatus are not included.

The response is a web page, but it is also valid XML, so in PowerShell you get
an XML object. Example which lists the requests in the log:

```powershell
$Page = Invoke-RestMethod -Uri '192.168.0.123/diag?print=1'
$Page.html.InnerText -split '\r?\n' | Select-String '\] (GET|POST) /'
```

### Internal requests

The log from [/diag](#diag) shows that the player also sends requests to itself,
with `127.0.0.1` or `_internal_` as the address. Some of them are described
here, for example [/RadioBrowse](#radiobrowse), while others seem to be for
internal use only:

- /update is sent each time /ui/Home is requested, see [/ui](#ui).
- /UpdateDNS makes the player update its list of DNS servers. It is sent each
  time the player has obtained or renewed its IP address from the DHCP server.
- /BTPropertyChange is sent when something changes for Bluetooth, such as when
  it starts or stops playing. For example
  `/BTPropertyChange?type=CSR8675&adapter=true&connected=true&streaming=true`,
  where `CSR8675` is the Bluetooth chip.
- /Headphones tells if headphones are connected. Parameter `present` is `0` when
  they are not.
- /reload makes the player load a file again, after it has been copied from
  another player, for example when the account for a music service has changed.
  The parameters are `file`, `name` and `service`.
- /StopIRRecording is sent each time /diag is requested. Most likely it ends "IR
  Learning", see [/ShowIRCodes](#showircodes).
- /ClientTracking and /QualityPlayed, both with parameter `clear` set to `1`,
  are most likely for the [statistics
  collection](https://support.bluos.net/hc/en-us/articles/360000447148-What-is-Statistics-Collection),
  which can be turned off in the official app.

This was seen in version 4.18.26, except for /Headphones, which is from a [log
from version
3.8.8](https://support1.bluesound.com/hc/en-us/community/posts/360044210113-Unifi-AP-HD-In-Wall-and-BlueSound).

TODO: Still unknown what these do. They are not mentioned in the official
documentation, and not used directly by version 4.18.1 of the official app:

- /update, see above.
- /hraenabled, which is on port 80. It is sent for example when Bluetooth starts
  or stops playing.
- /captures, with parameters `playnum`, `device` and `action`. It has not been
  seen in the log.

## NAD devices

BluOS is only one part of the amplifiers, preamplifiers and receivers from NAD.
What belongs to the rest of the device is not necessarily available in the BluOS
API. This includes going into standby, and the listening modes of receivers.
Many of these devices do however have a second interface, which can be used
instead.

Nothing in this section has been tested as part of writing this documentation,
it is all based on the sources that are mentioned.

### NAD control protocol

This is a text based protocol for a TCP connection to port 23, or RS-232. It has
nothing to do with BluOS. NAD has documented it in "Ethernet/RS232 Protocol for
NAD Products", and in lists of commands for some of the models. A few of them
are published on
[nadelectronics.com](https://nadelectronics.com/pages/software), and there is a
collection in
[nad_serial.py](https://github.com/rrooggiieerr/nad_serial.py/tree/main/official_documentation).

Commands consist of the name of a variable and one of the following operators:

- `Main.Power?` gets the current value.
- `Main.Power=Off` sets a new value. Invalid values are ignored.
- `Main.Power+` and `Main.Power-` change to the next or previous of the valid
  values.

A command is terminated by a carriage return and/or a line feed, and NAD
recommends to start with one as well. The answer has the same format, e.g.
`Main.Power=Off`. The device can also send other values at any time, so look for
the right name in what it returns.

Sending only `?` returns everything that the device supports, including the
current values. This is a tip from @soft79 in [issue
1](https://github.com/albertony/blushell/issues/1), and it is also how
[nad-api](https://github.com/Ramblurr/nad-api) finds out what a T 778 supports.
Use a telnet client for it, such as PuTTY, because the function below only
returns a single value.

The protocol may not be officially supported on all of these devices. According
to a [forum
post](https://www.avforums.com/threads/nad-t-778-flagship-avr-discussion-help-experiences.2274098/post-28212161)
from 2020, NAD does not support it on T 778. The author also experienced that
the device stopped responding when too many connections had built up, so always
close the connection when done, as the function below does.

PowerShell example:

```powershell
function Send-NadCommand([string] $Device, [string] $Command) {
    $Client = New-Object System.Net.Sockets.TcpClient($Device, 23)
    try {
        $Stream = $Client.GetStream()
        $Stream.ReadTimeout = 15000 # Milliseconds, turning on takes some seconds
        $Bytes = [System.Text.Encoding]::ASCII.GetBytes("`r${Command}`r")
        $Stream.Write($Bytes, 0, $Bytes.Length)
        # Read until there is a complete line with the variable from the command
        $Name = [regex]::Escape(($Command -replace '[-+=?].*$'))
        $Answer = ''
        while ($Answer -notmatch "(?:^|[\r\n])(${Name}=[^\r\n]*)[\r\n]") {
            $Byte = $Stream.ReadByte()
            if ($Byte -lt 0) { throw 'Connection was closed without an answer' }
            $Answer += [char] $Byte
        }
        $Matches[1]
    } finally {
        $Client.Close()
    }
}
```

Start with something harmless, to see if the device supports it:

```powershell
Send-NadCommand 192.168.0.123 'Main.Model?'
Send-NadCommand 192.168.0.123 'Main.Power?'
```

### Standby

There is no known request in the BluOS API for going into standby. It is not in
the official documentation, and there is no such function in the official app.
The best one can do is to stop playback, and then wait for the device to do it
by itself. On NAD C 658 this takes 20 minutes, and requires that the setting
Auto Standby is on.

With the NAD control protocol it can be done immediately:

```powershell
Send-NadCommand 192.168.0.123 'Main.Power=Off'
```

According to Home Assistant their
[integration](https://www.home-assistant.io/integrations/nad/) has been tested
with the protocol on NAD C 658, and this is the command that it uses for turning
off. Others have used it with
[C 368](https://github.com/xperseguers/bluos-companion),
[M33](https://github.com/jaccobezemer/uc-intg-nad-powercontrol) and
[T 778](https://github.com/Ramblurr/nad-api).

If you want to use the integration in Home Assistant, set option `type` to
`Telnet` and `port` to `23`, because the default port is 53. This is what has
[worked for T 778](https://community.home-assistant.io/t/nad-t778-state-unknown/295286/7).

To turn it on again, use `Main.Power=On`. This requires that the network is
active in standby, which according to the manuals depends on the settings of the
device:

- On C 658 the setting Network Standby must be on. If Auto Standby and Auto
  Sense are on as well, then it should also turn on by itself when playback is
  resumed from the app. The manual does not say if `Main.Power=On` needs them
  too, so it may be best to turn on all three.
- On T 778 the setting CEC/LAN/BluOS in Standby must be on.

### Listening mode on NAD receivers

The listening modes of NAD receivers, such as "Stereo" and "Enhanced Stereo" on
T 778, do not seem to be available in the BluOS API. The response from
[/SyncStatus](#syncstatus) on the similar T 758 does not have the
`audioPresetUrl` that is needed for [/audioPreset](#audiopreset). If it is
present on T 778, then try that first.

With the NAD control protocol it is variable `Main.ListeningMode`:

```powershell
Send-NadCommand 192.168.0.123 'Main.ListeningMode?'
Send-NadCommand 192.168.0.123 'Main.ListeningMode=EnhancedStereo'
```

NAD does not seem to have published a list of commands for T 778. These values
are from a [list of
settings](https://github.com/dschoepel/openhab-binding-nadavr/blob/main/doc/T778_Commands.pdf)
that the author of an openHAB binding has read from a T 778:

- `EnhancedStereo`
- `DolbySurround`
- `NeuralX`
- `None`, which the openHAB binding calls "Direct". According to the manual it
  means that the source is played in its native format.

The manual also mentions the following, where the values are from the commands
for the older T 777:

- `StereoDownmix`
- `AnalogBypass`
- `EARS`

There is no separate value for "Stereo", it depends on the source. This is from
a reply by @soft79, for a T 758, in [issue
1](https://github.com/albertony/blushell/issues/1):

- `None` when the source is stereo (PCM).
- `StereoDownmix` when the source is multichannel. With `None` all of the
  channels are played instead, which is what "Direct" is.

This fits with the manual for T 778, which says that multichannel recordings are
played as "Stereo Downmix" in this mode. `Main.Audio.Channels?` can probably be
used to find out what the current source is, on T 778 it was `2/0.0` for stereo.

To see which values are available for the current source, send
`Main.ListeningMode+` repeatedly.

The default listening mode for each type of input signal can also be changed,
for example with `Main.ListeningMode.PCM.Stereo` and
`Main.ListeningMode.Analog`.

### Tone controls on NAD devices

Tone controls are available in the BluOS API on some NAD devices, but not on all
of them, see [/alsa_setting](#alsa_setting). It is not known if C 658 and T 778
have them, so check that first.

With the NAD control protocol they are variables `Main.Bass` and `Main.Treble`,
and `Main.ToneDefeat` which is `On` when they are bypassed. These have been seen
on T 778. On the older T 777 the range is from `-10` to `10` in steps of 2.

## Sources

The starting point was a
[thread](https://helpdesk.bluesound.com/discussions/viewtopic.php?f=4&t=2293&sid=e011c0bdf3ede3ea1aeb057de63c1da8)
on the official Bluesound forum. I also looked at the [Python Bluesound
API](https://github.com/venjum/bluesound) by @venjum, which has implemented many
of the basic features mentioned in the thread.

### Reverse engineering

Most of the information is from my own investigations, mainly by reverse engineering
what the [BluOS Controller desktop application](https://bluos.io/downloads/)
is doing. My main tool for reverse engineering APIs is [Telerik Fiddler](https://www.telerik.com/fiddler).
In this case the official desktop client application is based on Electron (Chromium),
and then it is possible to open up the built-in developer tools using "secret"
shortcut Ctrl+Shift+E (or Ctrl+E+V), which is also very useful.

You could also use [Wireshark](https://www.wireshark.org).

### Official API documentation

Since this was written an official API documentation has been published on
[bluos.io/downloads](https://bluos.io/downloads/), as a downloadable PDF named
"BluOS Custom Integration API". The version used here is
[1.7](https://bluos.io/wp-content/uploads/2025/06/BluOS-Custom-Integration-API_v1.7.pdf)
from April 2025.

The official documentation is incomplete. It says that it is a subset of the
full protocol, and it has for example no requests for alarms, tone controls,
listening modes or standby.

### Other projects

There are also different plugins for integrating into specific home automation
systems. The following projects have been useful sources of information, some of
them include actual responses from different players:

- [pyblu](https://github.com/LouisChrist/pyblu) : Python library for BluOS.
- [bluesound_alt](https://github.com/aunefyren/bluesound_alt) : BluOS
  integration for Home Assistant.
- [bluos-companion](https://github.com/xperseguers/bluos-companion) : BluOS
  integration for Home Assistant, with extensive use of the local library.
- [nad_serial.py](https://github.com/rrooggiieerr/nad_serial.py) : Python
  library for the NAD control protocol.
- [nad-api](https://github.com/Ramblurr/nad-api) : REST API for the NAD control
  protocol, tested with T 778.
- [nadavr](https://github.com/dschoepel/openhab-binding-nadavr) :
  openHAB binding for the NAD control protocol, tested with T 778.
