# SkyNet core client API (version 1)

The core plugin owns the connection. An optional IUP or RmlUi plugin
can use its Lua functions and listen for game events. It does not
need to open its own socket or load the bundled libraries.

This is a development API. It connects to the saved server using
plain TCP and U32BE frames. The default is `127.0.0.1:6736`. Game login
uses the current VO character and supports website-managed accounts on
public servers. Use separate game credentials; the connection is not encrypted.

## Functions

The core publishes a global table called `SkynetClient` when it loads.
Check its `version` field (currently `1`). Use dot syntax when calling
its functions; they do not take a self argument.

| Function | Return value |
| --- | --- |
| `SkynetClient.Connect()` | true if an attempt started, or nil and an error if rejected |
| `SkynetClient.Disconnect()` | true, or nil and an error if there is no connection |
| `SkynetClient.Status()` | A new table with the connection state, connection ID (if active), host, port, pending request count and account_state |
| `SkynetClient.Login(username, password)` or `SkynetClient.Login()` | A local login request ID, or nil and an error |
| `SkynetClient.GetAccountSettings()` | A new table with saved, matches_server, username (if matched), and auto_login |
| `SkynetClient.GetRemoteSettings()` | A new snapshot of the current server settings state and preferences |
| `SkynetClient.RefreshRemoteSettings()` | true if a refresh was requested (may be queued), or nil and an error if not logged in |
| `SkynetClient.GetPresence()` | A fresh copy of the current live alliance roster and its state |
| `SkynetClient.RefreshPresence()` | true if a fresh subscription was queued, or nil and an error |
| `SkynetClient.ListPresence()` | A local presence list request ID, or nil and an error |
| `SkynetClient.GetSightings()` | A new snapshot of recent alliance sightings and grants |
| `SkynetClient.RefreshSightings()` | Queues a fresh sighting access request |
| `SkynetClient.GetStandings()` | Returns the current alliance cache status |
| `SkynetClient.GetStanding(vo_character_id)` | Reads one target from the complete local cache |
| `SkynetClient.RefreshStandings()` | Queues a fresh alliance standings list |
| `SkynetClient.SetCredentials(username, password)` | true if saved, or nil and an error |
| `SkynetClient.ClearCredentials()` | true if cleared, or nil and an error |
| `SkynetClient.SetAutoLogin(enabled)` | true if saved, or nil and an error |
| `SkynetClient.Logout()` | A local logout request ID, or nil and an error |
| `SkynetClient.GetAccount()` | A new table with account state, connection ID (if active), and player and character identities when known |
| `SkynetClient.GetServer()` | A new table with the saved host and port |
| `SkynetClient.SetServer(host, port)` | true if saved, or nil and an error if rejected |
| `SkynetClient.ResetServer()` | true if the default server was saved, or nil and an error |
| `SkynetClient.GetAutoConnect()` | Boolean saved automatic connection preference |
| `SkynetClient.SetAutoConnect(enabled)` | true if the boolean was saved, or nil and an error |
| `SkynetClient.Request(message, reply_action)` | A local request ID, or nil and an error if rejected |
| `SkynetClient.SendChat(channel, text)` | A local chat request ID, or nil and an error if rejected |
| `SkynetClient.Print(message)` | Prints an orange label and white text |
| `SkynetClient.PrintError(message)` | Prints an orange label and red text |
| `SkynetClient.GetCharacterAppearance(vo_character_id)` | Fresh table with available native faction and guild data, or nil and an error for an invalid ID |
| `SkynetClient.GetFactionAppearance(faction_id)` | Fresh table with native faction name and color when available |
| `SkynetClient.PrintCharacter(before, name, appearance, after)` | Prints a faction-colored character name and optional guild tag, surrounded by white text |

A successful Connect return does not mean the socket is connected
yet. Wait for the connected state. Both connecting and connected
attempts can be canceled. Automatic connection is off by default.
Leaving the VO character, game server disconnect and interface unload close
the socket. Skynet account logout keeps the socket open.

Settings use VO's built-in gkini configuration API. A host and port
are saved together under section `skynet`, key `server_v1`.
Accept a DNS host name or IPv4 address and an integer port from
1 to 65535. The port may also be a decimal string. Disconnect before
changing settings. A successful change updates the saved endpoint and
emits a SETTINGS event, but does not automatically connect. A missing
setting uses the default; an unreadable or invalid value also reports
an error. Failed saves leave the live endpoint unchanged. When connected
or connecting, Status describes the endpoint of that attempt; when
disconnected it describes the configured endpoint. Server settings do
not contain passwords.

The automatic connection preference is stored independently in
`auto_connect_v1`. Enabling it makes one attempt if already in the
game, otherwise when VO raises `PLAYER_ENTERED_GAME`. A guarded
`IsConnected()` and `GetCharacterID()` check handles interface reloads
while playing. The READY event precedes automatic connection. The
client never retries a failed automatic connection, and a manual
disconnect is respected until a new game session or an explicit
connection request. Disabling automatic connection does not disconnect.
If the stored endpoint cannot be read or validated, the core skips
automatic connection even if the preference is on.

### Displaying character names

`GetCharacterAppearance(vo_character_id)` obtains the following
optional fields from VO, without making a Skynet request:

- `faction_id`: numeric native faction ID.
- `faction_name`: native faction name, when available.
- `faction_color`: six uppercase hex digits, without a color escape
  or a CSS hash prefix (for example `1234AB`).
- `guild_tag`: native guild abbreviation. An empty string means no
  guild; a missing field means VO could not supply the tag.

For a confirmed player target, an interface plugin can pass these
fields to its own UI, or use the chat formatter:

```lua
local info = SkynetClient.GetCharacterAppearance(vo_id)
SkynetClient.PrintCharacter("Target: ", name, info, ": ALLY")
```

Only the name and guild tag use the faction color. Other text is
white and the Skynet prefix is orange. Unknown faction color uses
white; no guild tag means no brackets. The formatter rejects invalid
colors and control bytes in text. To display a remote account, roster,
chat sender or observer identity, pass the server's record as the
appearance argument; the formatter resolves its `faction_id` against
VO's native palette. Server records contain optional faction ID and
guild tag, not a raw color escape.

### Game account login

After connecting and entering the game, call `Login(username, password)`
with **game** credentials. It obtains the current name and permanent ID
from VO using `GetPlayerName()` and `GetCharacterID()`. The request sends
`character_name` and `vo_character_id`; callers cannot supply either. Public login requires game credentials linked
to a website-managed account. Never enter the website password here. VO may
keep its own command history. Login with supplied credentials does not
save them automatically.

Use `GetAccount()` or the ACCOUNT event to see the result. A login request
ID only means the request started. Account state is one of `logged_out`,
`logging_in`, `logged_in`, or `logging_out`. A successful login includes
`player = {id, username}` and `character = {id, player_id, name, vo_character_id}`.
The first two IDs in the character are Skynet IDs; `vo_character_id`
is the permanent VO ID supplied by the game. A schema 22 server also
includes optional `faction_id` and `guild_tag` in the character record.
The client sends the current native values during login when available;
an explicitly empty guild tag means no guild. Older servers may omit
both fields. The core verifies that the
reply confirms the requested VO ID before accepting the login. Previously retired records cannot log in until a Skynet administrator removes the old record. A removed character can log in again and receives a new Skynet ID. This
does not prove VO character ownership.
Player and character fields are absent when logged out. They remain
available during logout until the server confirms it. The core serializes
login and logout and resets identity on disconnect.

Use `Logout()` to end the Skynet login without disconnecting. The generic
Request function does not accept account login, logout, registration or
character selection (or their expected reply actions); the core owns
identity. Account setup is handled outside the game client. Other account
queries such as `account.status` may use Request. Wait for a successful
login before sending authenticated RPCs.

### Saved credentials

SetCredentials saves one game login for the configured server. It stores
the endpoint, username, reversibly encoded password and auto-login flag
together in the `account_v1` setting. Encoding is not encryption.
Someone with access to VO's settings can recover the password. Do not
use website or VO passwords here. ClearCredentials removes this record
and turns off automatic login. Neither action changes the current
logged-in identity.

GetAccountSettings returns `saved` (a valid record exists),
`matches_server` (it matches the configured endpoint), `username`
(only when matched) and `auto_login` (effective preference). There is
no public password getter. Settings events contain only this safe snapshot.
A different endpoint cannot use the saved login. Returning to its
original endpoint restores the record and its preference. Saving a
new login replaces the old record; its auto-login flag is preserved
only when saving for the same endpoint. Unreadable or invalid settings
disable automatic login.

Login() with no arguments uses the matching saved credentials.
Login(username, password) still uses the supplied credentials for this
request only. SetAutoLogin takes a boolean; enabling requires saved
credentials for the current endpoint. It does not open a connection.
If the connection is active, enabling may start a login when the current
VO character is available and there has not been an attempt on that
connection. Otherwise, login starts when a later connection is ready
and the player is in the game. Auto-connect remains independent.
The core attempts automatic login at most once per connection and
never retries a rejected login. Manual login and logout take priority;
use Login() again or reconnect to try again.

### Remote plugin settings

The server stores account and character preferences. They are **not**
the local connection and login settings. The core reads them
automatically after a successful manual or automatic login. When the
server sends `settings.invalidated`, the core requests a fresh
snapshot. No setting values need to be stored using gkini.

`GetRemoteSettings()` returns a new table with:

- `state`: `not_logged_in`, `loading`, `ready`, or `error`.
- `connection_id`: local connection ID when active.
- `character_id`: the selected Skynet character ID while logged in.
- `account`: present only when ready. Boolean `show_public_chat` and
  `show_alliance_chat`.
- `character`: present only when ready. Boolean `show_target_standing`.
- `reason`: an explanation when a refresh fails.

The server sends 0/1 (or JSON booleans); the core converts those to Lua
false/true. All settings are present when ready. A missing or invalid
required value, or a reply for another character, is an error. Extra
settings from a newer server are ignored until the core supports them.

Read the current snapshot when an interface plugin loads. Listen for
`SKYNET_CLIENT_REMOTE_SETTINGS` to receive later changes. For example:

```lua
local listener = {}
function listener:SKYNET_CLIENT_REMOTE_SETTINGS(event, data)
    if data.state == "ready" then
        -- Pass data.account and data.character to your own display code.
    end
end
RegisterEvent(listener, "SKYNET_CLIENT_REMOTE_SETTINGS")
```

The core clears the old snapshot before refreshing, on logout, and on
disconnect. It does not publish a stale response if another invalidation
arrived while the read was pending. Multiple such notifications request
just one follow-up read. A background read waits for already-pending RPCs
to finish. The server may reject other identity-scoped requests sent
while a settings read is in progress; wait for that read to finish
before retrying them. Ping is unaffected. A rejected logout refreshes
the current settings again. Successful logout keeps the TCP connection
and retires an outstanding settings read.

Use `RefreshRemoteSettings()` or `/skynet settings refresh` to request
a manual refresh, for example after a server error. A received error
does not disconnect; a request timeout follows the core's existing
connection-close policy. Update the server before using this version
of the plugin. The generic Request API does not send settings reads
or writes; settings changes belong on the website.

These display preferences control automatic output in the game.
Public and alliance chat messages honor `show_public_chat`
and `show_alliance_chat` independently. Automatic target notices
honor `show_target_standing`. Connection notices, errors and command
responses are not suppressed by these preferences.

Incoming `chat.message` events still reach listeners through
`SKYNET_CLIENT_MESSAGE` when chat display is off, including while
settings are loading or unavailable. The core prints automatic chat
only when the current login's settings are ready and the corresponding
channel is enabled. It does not buffer or replay hidden messages.
Sender guild tags and faction colors use the same display helpers as
other character names. Chat lines use [Public] in light purple
(#C8A2FF) or [Alliance] in cyan (#00FFFF), without the [Skynet]
prefix. The colon and message use the same color as the channel
label and flight prompt. Names and guild tags retain their native
faction color (white when unknown). The normal and error output
helpers still use the [Skynet] prefix.

A UI plugin can display received chat in its own panel regardless of
the native chat settings. Standings cache updates and VO target events
also remain available when automatic target notices are off.

### Sending chat

Use the same core function from any UI plugin:

```lua
local id, err = SkynetClient.SendChat("alliance", "Meet at Dau L-10")
```

The channel is `public` or `alliance`. The text must be nonblank
and fit on one line, up to 512 characters. The server uses the
logged-in character, confirms alliance membership and broadcasts
the message. The client does not supply a sender or alliance ID.

A request ID means the request was accepted by the core; it does
not confirm delivery. Listen for `SKYNET_CLIENT_REQUEST_RESULT`
with action `chat.send` and the matching local request ID. A received
`chat.send_result` with `ok` set to true or 1 confirms success.
A rejection has an error message. If no result arrives, delivery
is unknown; do not retry automatically. Only one chat send can be
pending at a time. The normal `chat.message` event carries the
server broadcast, including to the sender. The core does not
create a duplicate local echo.

The native chat adapter uses this same function and has no effect
on incoming events or website preferences. The station and Navigation
selectors start automatically on supported game interfaces.
The flight chat prompt commands are `say_public` and `say_alliance`.
The selectors can be turned off for the current interface session
with `/skynet chat native off`. The shared SendChat API remains
available regardless of native widget support.

### Alliance presence

The core reports its own current sector after successful game login,
then on VO's `SECTOR_CHANGED` and `SECTOR_LOADED` events.
It uses the confirmed event sector ID or `GetCurrentSectorid()`.
An unknown sector clears the previous location with JSON null.
The server already starts each login with an unknown location, so
no initial null report is necessary. An unavailable getter is skipped.
The core verifies that the current VO character matches the Skynet
login before sending location data.

Only one `presence.update` is pending at a time. Changes while it is
pending are combined into the latest sector. Successful duplicate
reports are skipped. There is no polling or automatic retry after a
rejected report. A later sector event can try again. Logout and
disconnect end the current login's presence.

When a game login reply advertises `presence_live: 1`, the core
automatically sends `presence.subscribe`. The server checks the
current alliance and `presence_read` permission before sending a
snapshot. Later `presence.changed` events update the roster without
polling. The core verifies the alliance and next revision before
accepting each change. A revision gap clears the roster and queues
a fresh subscription.

`GetPresence()` returns a fresh table. The state is one of:

- `not_logged_in`: no current game login.
- `unsupported`: the server has no live presence feature.
- `loading`: waiting for an authorized snapshot.
- `paused`: waiting for an access change to finish.
- `ready`: the roster is current.
- `error`: a subscription failed; `reason` explains why.

Only a ready snapshot has `alliance_id`, `revision` and `characters`.
The latter is an ordinary Lua array of copied rows, sorted by name.
Each row includes `id` (Skynet character ID) and `name`. Known sectors
add `sector`, `sector_name`, `system_id` and `system_name`.
`updated_at` is server Unix time, if a location was reported.
Optional `faction_id` and `guild_tag` describe the character.
Optional `sector_faction_id` is the sector's faction, reported by the
game client once its sector has loaded. All three are display fields.
Lua nil means
a location or timestamp is unknown. The server's roster is the current
state, not a location history.

Listen for `SKYNET_CLIENT_PRESENCE` when the state or roster changes.
Read `GetPresence()` for the current state. A permission or membership
invalidation clears the roster, including any pending older snapshot.
On logout or disconnect, the cache is cleared. `RefreshPresence()`
can explicitly queue a fresh subscription on a supported server.

`ListPresence()` still requests a fresh `presence.list` with no
parameters. It requires game login and the server checks
`presence_read`. It returns results via `SKYNET_CLIENT_REQUEST_RESULT`
with action `presence.list`, and also prints to the chat console.
Check `received`, `presence_current` and `message.ok` before using
the result. See the [server presence API](https://github.com/haxmeister/VO-Skynet-Server/blob/feature/server-foundation/docs/api.md#presence-list).
A late reply from an ended login cannot become the next login's result.

The `/skynet presence` command uses the live roster when ready.
On older servers or after a subscription error it requests a manual
snapshot. Use `/skynet presence refresh` to reload a live roster.
The generic `Request` API cannot send presence actions
or reserve presence reply or event actions. Reporting location
remains owned by the core, not UI plugins.

#### Native presence HUD

The optional adapter reads `GetPresence()` on presence and
account events. It shows only a ready roster, ignores the local
Skynet character ID, and includes up to six other characters and
their sector names. Guild tags and names use the game's character
faction palette. Sector names use the reported sector faction from
the same palette. Missing colors use the normal panel text color.
Unknown sectors get an explicit label.
A final line shows the number of additional online members.

The panel uses the legacy `HUD.pluginlayer` when exposed by VO,
or an empty native auxiliary HUD box (`layer3_other1` or
`layer3_other2`). It verifies native parent handles before editing
only its own labels. No dialog or focus-taking control is created.
HUD show/hide and reload events update or hide the panel. There
are no UI timers or additional network requests. Permission and
identity changes clear its contents using the same roster events
that other UI plugins receive. Interface teardown leaves native
widget destruction to VO.

The panel is on by default each time the interface loads, but only
renders a ready, authorized roster. Commands are
`/skynet presence hud on`, `off`, `toggle` and `status`.
The existing `/skynet presence` still shows the complete list.
Sector colors require a server and reporting client that support the
optional `sector_faction_id` field. Older clients and servers still work;
missing sector faction information uses the normal panel color.

### Alliance sightings

Sightings are separate from live alliance presence. On a server that
advertises `sighting_live: 1`, the core requests its two sighting grants
after login. When reporting is allowed, it checks local contacts on
sector load or change and player entry or exit. The 250 ms local timer
combines nearby events; nothing polls the server. Event arguments are
not treated as player IDs. The core uses `ForEachPlayer`,
`GetPlayerName`, and `GetCharacterIDByName` to identify contacts.
The local player, NPC names beginning with *, and ambiguous or
unconfirmed IDs are skipped. A fresh scan also runs every 10 seconds
while reporting is allowed. Empty scans send no reports.

Reports wait for the observer's sector to be acknowledged by
`presence.update`. A contact is reported as soon as it is found and
renewed after 10 seconds if still visible. New scans replace waiting
contacts, and a sector change clears the waiting set. One RPC is in
flight at a time. Servers advertising `sighting_batch: 1` receive up
to 64 players per report; older servers receive individual reports.
The server independently checks `sighting_report` and
`sighting_receive`.

`GetSightings()` returns a fresh table, including `state`,
`connection_id`, `character_id` when logged in, optional `reason`
and `alliance_id`, and boolean `can_report` and `can_receive`.
States are `not_logged_in`, `unsupported`, `loading`, `paused`,
`ready` and `error`. The `sightings` field is a Lua array of up to
256 recent sightings, ordered by new encounters or sector changes.
Renewing the same location keeps its row in place. Each includes `name`,
optional `vo_character_id`, `sector`, `sector_name`, `reported_at`
(server Unix seconds), `encounter_at` (first report time in the
current sector), `age_seconds` (local seconds since receipt),
optional `faction_id`, `guild_tag`, `sector_faction_id`, and a copied
`observer` table with Skynet ID, name and optional appearance fields.
Reports with a VO ID replace older reports for that ID, even when
a different member reports the contact. Legacy reports are keyed by
name. A report expires 30 seconds after receipt; no history is saved
or replayed. Equal encounter timestamps are ordered by first receipt.
A renewal retains known faction and guild fields if the new report
omits them. Sector faction is retained only for the same sector.

Listen for `SKYNET_CLIENT_SIGHTINGS` on a report or
`SKYNET_CLIENT_SIGHTING_ACCESS` on access changes. Call
`GetSightings()` when rendering so expired reports are excluded.
An access change, logout or disconnect clears the cache and
waiting reports. `RefreshSightings()` may be used to check grants
again. It clears existing sightings. The generic Request API
cannot reserve sighting actions.

`/skynet sightings` displays the current cache and grants.
`/skynet sightings probe` lists locally confirmed contacts without
making a report. It helps test the native APIs in the game.
`/skynet sightings hud on`, `off`, `toggle` and `status` control a
passive HUD panel independent of alliance presence. It is on by
default, but renders only when receiving is permitted. Both panels
share a centered native row between the radars, with presence on
the left and sightings on the right in fixed slots. The sightings HUD
excludes the local game character and characters whose known
locations are already displayed by the presence HUD. This filter
only affects the HUD, not `GetSightings()` or the text command.
When visible with active rows, a one-second local timer updates
age and expiry.
Known native colors and authorized live sector data can fill in
missing sighting colors. It never creates dialogs, takes focus, or
polls the server.

### Native map research (retired experiment)

Live tests on January 1–2, 2027 confirmed the ship navigation map
at `PDAShipNavigationTab[1][1][1][1]` (type `navmap`). The ship,
station (`StationPDAShipNavigationTab`) and capship
(`CapShipPDAShipNavigationTab`) roots were exposed as userdata.

`CURRENTID` agreed with the actual sector but `CLICKEDID` could
be stale when viewing another system. Setting a
`COLOR<sector ID>` widget attribute painted a temporary sector
color and setting it to nil cleared it in the direct flight
test. Attribute readback alone did not establish that the color
was drawn. The flight and docked PDAs had separate map widgets.

VO's [August 2019 release notes](https://www.vendetta-online.com/newsletter/08.2019/newsletter.08.2019.html)
describe sector note colors. A live native note at Dau M-10
confirmed `SystemNotes[19][4765]` was note text and
`SystemNotes[19].colors[4765]` held the numeric color 127.
The widget's `COLOR4765` was nil. The subsequent temporary
shared-color experiment did not establish reliable rendering or
persistence behavior. We did not verify a shared redraw API.

The experimental map adapters and commands were removed in
favor of a passive HUD panel. The old implementation is preserved
in Git history. The running client does not modify the
navigation map or native notes.

### Alliance standings and warranties

The core loads the complete alliance cache after game login, using the
schema 21 server API. It waits for the initial remote settings read
and any already-pending requests. Each page uses a numeric VO ID
cursor and the same alliance revision. Only a complete list is made
available to callers. A target does not need a Skynet account.

- `GetStandings()` returns a fresh status table. States are
  `not_logged_in`, `loading`, `ready`, `unavailable` (no alliance or
  no reading permission), and `error`. While logged in, it contains
  `connection_id` and `character_id`. When ready it also has
  `alliance_id`, `revision`, `count`, `server_time`, and, when the
  VO clock is available, `estimated_server_time` (Unix seconds).
  `reason` explains errors or unavailable access.
- `GetStanding(vo_character_id)` returns a copy of the cached target
  record. The ID must be a positive numeric VO ID (at most 15 digits).
  It returns `nil, reason` if the cache is not ready or the ID is
  invalid. If ready but the target has no record, it returns `nil`
  without a reason. No network request is sent.
- `RefreshStandings()` requests a fresh list. It returns true if
  queued or `nil, reason` if not logged in.

A record includes `vo_character_id`, display `name`, base `standing`
(`ally`, `neutral`, `kos` or nil), `note`, and optional
`warranty_expires_at` (Unix seconds). The client also supplies
`effective_standing`: `protected` for an active warranty, the base
standing after expiry, or `unknown` if no base standing is set.
When a warranty is present and the client cannot estimate the current
server time, `effective_standing` is nil. In that case the raw expiry
and base standing still exist, but should not be shown as current
protection status. `warranty_remaining_seconds` is present for a
warranty only when an estimate is possible, and is 0 if expired.

The time estimate anchors the server's timestamp to
`gkmisc.GetGameTime()` (milliseconds) at the last accepted page or
change event. It is approximate because of network delay and the
server's one-second timestamp. A missing or backwards clock invalidates
the estimate until a fresh timestamp arrives. The core does not send
expiry events or use a timer for every target; query the current record
when it is needed.

Listen for `SKYNET_CLIENT_STANDINGS` for cache status and revision
changes. A ready cache applies the next revision of `standing.changed`
by VO ID, including deletions. A gap, membership or permission
invalidation clears the full cache and reloads it. If a change arrives
while paging, the core abandons the partial list and starts again.
Older in-flight pages cannot install data in a new cache. The cache
is cleared on logout or disconnect and reloaded after a rejected
logout. It never saves alliance data to the VO configuration.

The generic `Request` API cannot send `standing.list` or use any
standing update event as an expected reply action. It can send the
server's `standing.set`, `standing.remove`, `warranty.grant`, and
`warranty.revoke` actions with the correct permanent VO ID when
logged in. Wait for background requests to finish before editing.
Server permissions still decide whether a write is allowed. Never
retry a warranty grant blindly after losing its result.

The slash commands `/skynet standing target`, `/skynet standing set`,
`/skynet standing remove`, and `/skynet warranty grant/revoke`
confirm the player's target ID using VO's name lookup and radar list.
The target command reads the cache; edits send a server request.
When the character setting `show_target_standing` is on, the core
listens for VO's `TARGET_CHANGED` event. A short one-shot timer lets the
target data settle, with at most one local retry. The core reads only
complete standings for the current login. When it recognizes the
native flight HUD, it owns one extra label below the ship type, using
the current native font. The original game rows are unchanged. The
label hides on target change, unknown targets, or loss of access.

The same preference enables the optional native K character-info
section. VO's CHARINFOMENU_TOGGLE event schedules
a short local refresh. The section confirms the title's identity
using the permanent ID, reverse name lookup, matching guild tag
when present, and radar agreement. It does not rely on the current
flight target. Character identity outside radar range is not yet
supported. The panel uses the existing native styled subframe and
shows the base standing independently of the warranty. It reads
only a ready cache for the current login, with no per-target
standing RPCs. One timer checks the open dialog and updates the countdown locally;
it stops when the dialog closes, the game ends, or the interface
unloads. A failed layout check or unavailable access clears any
verified visible owned section. The original native controls remain
unchanged.

When the native editing widgets are available, the K adapter requests
`alliance.status` to learn the two independent edit permissions.
The snapshot belongs to the current connection, selected character
and alliance, and is discarded when access or cache readiness changes.
It is not a per-target or countdown request. The server still
authorizes every write. The buttons use the same existing
`standing.set`, `standing.remove`, `warranty.grant`, and
`warranty.revoke` actions as the commands. Choosing a base standing
preserves the last cached note. Clear removes the base standing and
note only. Revoke removes the warranty only.

Grant... expands a native amount/unit control in the owned panel.
Opening or canceling it sends nothing. Confirmation validates a
positive whole duration (1-315360000 seconds per grant) and rechecks
the exact displayed character and current alliance. If the identity,
login, or access has changed, confirmation cannot edit a new target.
All edits wait for pending requests to finish and use server-confirmed
cache updates rather than optimistic data. A failed or uncertain
grant is never retried automatically. The native chooser is optional;
if it cannot be created, the grant button remains disabled.

An active warranty uses a one-second local timer to update the
display. After expiration, the base standing is displayed if known.
No lookup request is sent. The timer stops when protection is no
longer displayed. If the UI layout or font is not recognized or the
display fails, the plugin uses the existing compact chat notice.
Chat does not use a continuing timer and does not repeat an unchanged
standing. An unavailable warranty clock never claims active protection.

Pending notices and the countdown are canceled when the cache or
preferences become unavailable, on sector changes, logout, disconnect
or interface unload. The manual command remains available regardless
of the preference. Neither normal display prints a numeric VO ID.

### Automatic asteroid scans

The core captures `TARGET_SCANNED` directly in VO. It verifies the
event's node and object IDs against the current radar selection and
reads the sector during that callback. Mineral scans work with or without
a temperature line. Only ore names and numeric percentages are sent;
missing ores and temperature are omitted. The format is based on the old Flyboy and
Skynet2 plugins and still needs live confirmation.

The scanner sends only `action: "asteroid.scan"`, `sector`,
`object_id`, and `ores`. The server chooses the collection, checks
membership and permissions, and applies any existing collection
contributions. Client code cannot select a destination or fall back
to public on rejection.

Up to 32 unsent scans may wait behind other RPCs. One scan at a time
is in flight. Unsent scans are discarded on logout, disconnect, identity
or access change, and requests are never automatically retried. The
generic `Request` API does not accept `asteroid.scan` or
`asteroid.scan_result`; scans must come from the native event. Logout
waits for an outstanding scan reply (disconnect is always available).

Listen for the existing `SKYNET_CLIENT_REQUEST_RESULT` event with
`action == "asteroid.scan"` for the server's confirmation or error.
`SKYNET_CLIENT_ASTEROID_SCAN_ERROR` has a `reason` when queued scans
cannot be sent or must be dropped. The result is not a local cache.
The `/skynet scans` command shows the last matched result separately
from capture status. It clears on logout or a new login.
No PDA interface or asteroid search UI is included.

### General requests

Example request, once connected:

```lua
local id, err = SkynetClient.Request(
    {action = "system.ping"}, "system.pong")
if not id then SkynetClient.PrintError(err) end
```

For the server's supported actions and reply names, see the
[server API](https://github.com/haxmeister/VO-Skynet-Server/blob/feature/server-foundation/docs/api.md).
Use the expected RPC reply action, not a broadcast action. A request
ID is only for this Lua API; it is not sent to the server.

The current server does not provide request IDs. The core allows
only one pending request for each expected reply action. Replies
with different actions may arrive in either order. The server also
requires certain identity operations to run one at a time; callers
must follow those rules.

Connection and request timeouts are 10 seconds. If a request times
out, the core closes the connection and fails all pending requests.
A late reply could otherwise be mistaken for the reply to a new
request. No request is retried automatically. A failed request may
already have changed data on the server.

## Game events

The core calls VO's `ProcessEvent` with a name and a data table.
Use VO's normal `RegisterEvent` API to listen. The event data should
be treated as read-only, including nested message tables.

| Event | Data fields |
| --- | --- |
| `SKYNET_CLIENT_READY` | version |
| `SKYNET_CLIENT_SETTINGS` | host, port, auto_connect, account (same safe fields as GetAccountSettings) after a successful local save |
| `SKYNET_CLIENT_REMOTE_SETTINGS` | Same fields as GetRemoteSettings; a new snapshot after remote settings state changes |
| `SKYNET_CLIENT_PRESENCE` | Same fields as GetPresence; roster or state changed |
| `SKYNET_CLIENT_SIGHTING_ACCESS` | Same fields as GetSightings; access or state changed |
| `SKYNET_CLIENT_SIGHTINGS` | Same fields as GetSightings; a report was received |
| `SKYNET_CLIENT_SIGHTING_ERROR` | reason when a report could not be sent or was rejected |
| `SKYNET_CLIENT_STANDINGS` | Same fields as GetStandings; cache state or revision changed |
| `SKYNET_CLIENT_STATE` | state, connection_id, host, port, pending, auto_connect, account_state; reason and failed on disconnect |
| `SKYNET_CLIENT_ACCOUNT` | state, connection_id, player and character when known, optional reason |
| `SKYNET_CLIENT_MESSAGE` | connection_id, action, message (decoded server object) |
| `SKYNET_CLIENT_REQUEST_RESULT` | connection_id, request_id, action, reply_action, received, message when received or reason on failure; presence_current for presence requests |
| `SKYNET_CLIENT_PRESENCE_ERROR` | connection_id and reason if a queued sector update could not be sent |

Connection states are `disconnected`, `connecting` and `connected`.
IDs are local to this run of the core. Use connection IDs to
distinguish events from old connections. An API call may produce
events before it returns (for example, a synchronous socket error).
The state event is sent after the core has changed its state.
ACCOUNT reports changes to account state before the matching
REQUEST_RESULT, if any. Reasons include `login rejected`,
`logout rejected`, `logout complete`, `request not sent`, and
`disconnected`. Account snapshots are copies; passwords are not included.
An invalid successful identity reply closes the connection instead of
installing an incomplete identity.

Every complete valid server message produces a MESSAGE event,
including replies and unsolicited updates. A matched reply also
produces a REQUEST_RESULT event before the MESSAGE event.
`received = true` means a reply arrived, not that the RPC succeeded.
Check the server's `message.ok` value for RPCs that include it.
If the connection is lost, pending requests receive
`received = false` with a reason.

Example listener:

```lua
local listener = {}
function listener:SKYNET_CLIENT_STATE(event, data)
    -- Update your own controls based on data.state.
end
function listener:SKYNET_CLIENT_MESSAGE(event, data)
    -- Route data.message using data.action.
end
RegisterEvent(listener, "SKYNET_CLIENT_STATE")
RegisterEvent(listener, "SKYNET_CLIENT_MESSAGE")
```

UI plugins that load later should also read `Status()`, `GetAccount()` and
`GetRemoteSettings()`, and `GetStandings()` rather
than relying only on a READY event. Keep the interface separate;
the core does not require either UI toolkit.

## Chat output

The core uses VO's native chat color codes. Normal and error text
share the orange `[Skynet]` label (#FF7E00). Normal text is white
(#FFFFFF) and error text is red (#FF0001). The color returns to
white at the end of the line. Control characters in message text
are replaced with spaces to keep text from inserting color codes
or extra chat lines.
