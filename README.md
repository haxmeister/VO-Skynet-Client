# VO SkyNet Client

This repo contains the core SkyNet plugin for Vendetta Online. It will
connect to the SkyNet server and provide a Lua API and game events.
It does not need a separate RmlUi or IUP plugin. When available, the
optional native chat adapter uses VO's own chat controls.

The optional RmlUi interface lives at
https://github.com/haxmeister/VO-Skynet-RmlUi.

## Current step: automatic asteroid scan reporting

This branch contains our TCP library and a strict port of Lunajson
1.2.4 that does not use metatables. The strict port passed 47 compatibility
tests and all 25 policy checks in VO and is adopted as the JSON codec.
The transport uses U32BE framing, matching the updated server and desktop
client. Automatic connection is off by default.

Install the plugin folder in VO's plugins folder as you would other
plugins. It must contain `main.lua`, `TCP/`, `JSON/`, `Skynet/` and `tests/`.
Restart VO or reload its interface.

In the VO console, type:

```text
/skynet test json
```

The probe prints the Lua version, whether the two libraries loaded,
and its JSON test results. Please send the output to the developer.
Both compatibility failures and policy warnings should now be zero.
The decoder and encoder reject invalid UTF-8, duplicate object names
on input, invalid numbers, unsafe Lua table shapes, and overly large or
deep messages.

Run `/skynet test framing` in VO to test binary framing without a connection.
To test live communication, start the updated local SkyNet server
(`feature/server-foundation`, port 6736). In VO, run these commands:

| Command | What it does |
| --- | --- |
| `/skynet help` | Shows the available commands. |
| `/skynet connect` | Opens a connection to the saved server. |
| `/skynet server` | Shows the saved server address and port. |
| `/skynet server set <host> <port>` | Saves the server address and port. |
| `/skynet server reset` | Restores the default local server. |
| `/skynet server auto [on/off]` | Shows or saves the automatic connection preference. |
| `/skynet status` | Shows connection state and pending requests. |
| `/skynet ping` | Sends a public system ping on the open connection. |
| `/skynet account` | Shows the current account status. |
| `/skynet account character` | Shows the current VO character name and permanent ID. |
| `/skynet test target` | Compares two local VO lookups for a targeted player. |
| `/skynet test faction` | Shows the native player faction colors and current character guild tag. |
| `/skynet account set <username> <password>` | Saves game credentials for the current server. |
| `/skynet account clear` | Clears saved game credentials and turns off automatic login. |
| `/skynet account auto [on/off]` | Shows or saves the automatic login preference. |
| `/skynet account login [<username> <password>]` | Logs in with saved or supplied game credentials and the current VO character. |
| `/skynet account logout` | Logs out without closing the connection. |
| `/skynet settings` | Shows the current server-backed account and character settings. |
| `/skynet settings refresh` | Requests fresh plugin settings from the server. |
| `/skynet presence` | Lists online alliance characters and their sectors. |
| `/skynet presence refresh` | Requests a fresh live roster. |
| `/skynet presence hud [on\|off\|toggle\|status]` | Controls the flight HUD presence panel. |
| `/skynet scans [status/probe]` | Checks automatic asteroid scan capture; probe shows the last scan event text and IDs. |
| `/skynet sightings` | Lists recent alliance sightings. |
| `/skynet sightings hud [on\|off\|toggle\|status]` | Controls the player sightings HUD panel. |
| `/skynet sightings refresh` | Checks sighting permissions again and clears the local sighting cache. |
| `/skynet sightings probe` | Lists confirmed local player contacts without reporting them. |
| `/skynet standing` | Shows the alliance cache status. |
| `/skynet standing refresh` | Reloads the alliance cache. |
| `/skynet standing target` | Shows standing and warranty for the current target. |
| `/skynet standing set <ally/neutral/kos> [note]` | Sets the targeted player's base standing. |
| `/skynet standing remove` | Removes the targeted player's base standing. |
| `/skynet warranty grant <seconds>` | Grants or extends the target's warranty. |
| `/skynet warranty revoke` | Revokes the target's warranty. |
| `/skynet chat public <message>` | Sends a public Skynet message. |
| `/skynet chat alliance <message>` | Sends a message to your confirmed alliance. |
| `/say_public` | Opens the native colored Public prompt while flying. |
| `/say_alliance` | Opens the native colored Alliance prompt while flying. |
| `/skynet chat native [on/off/status]` | Turns the native station/PDA selectors on or off, or checks their status. |
| `/skynet disconnect` | Closes the connection. |

### Native chat

Public chat reaches logged-in Skynet characters, not VO channel 100.
Alliance chat reaches confirmed members of your alliance. Neither
channel relays to VO. You can also send chat from a desktop or
optional UI plugin using the core API.

Public chat uses light purple (#C8A2FF), and Alliance chat uses
cyan (#00FFFF). The channel label, colon and message text match
the color of the flight prompt. The sender's name and guild tag
keep their native faction color, or white if it is unknown.
Chat lines begin with [Public] or [Alliance], not [Skynet].
The orange [Skynet] label is still used for status and error messages.

Use the new slash commands even if native widget support is missing.
In flight, `/say_public` and `/say_alliance` open the built-in
chat input with a colored label. Bind those command names to your
own keys; this release does not assign keys or add entries to the
game's controls menu. The native command parser separates words;
the flight prompt joins them with single spaces.

Station and Navigation selectors are on by default when VO exposes
the required native controls. Remove the separate ChatProbe research
plugin if you still have it installed. Public and Alliance appear
next to the existing channel choices when you open a supported
station or PDA screen. Select one, type your message, and press
Enter. The native channel indicator continues to show the game's
own selected numbered channel.

The adapter checks the active screen twice per second while enabled.
It adds the selectors once per recognized editor and stops its timer
when leaving the game. Live testing confirmed normal station and
Navigation chat, flight prompts, screen transitions and disconnected
behavior. Maximized and capital ship chat are not yet supported.
Clear unsent Skynet drafts before leaving a screen.

You can turn the selectors back on with `/skynet chat native on`
and check their status with `/skynet chat native status`. The
direct-send commands and flight prompts remain available even if
the station/PDA selectors are off or unsupported.

If the connection is down or a request cannot be queued, the
station/PDA field keeps the message. It will not hand it to the VO
sender. Clear any old draft before switching to another destination or
logging into another character.
Use the game console for slash commands while a Skynet channel is
selected; the adapter will not send those commands as chat.
An accepted request clears the field shortly after Enter; a server
rejection or uncertain delivery is reported later. No automatic
retry or native fallback is used. The API permits one pending chat
send at a time.

To remove the added selectors, select a normal VO channel on
each tested screen and erase any unsent Skynet draft. In the console:

```text
/skynet chat native off
```

If cleanup cannot be confirmed, restart VO. Turning off the
selectors stops custom submissions from those fields and retains
the guard on any editor it cannot safely restore. If the adapter
detects that another callback replaced its chat hook, it disables
its selectors and attempts to lock the affected entry when needed.
Restart VO if a conflict is reported. Turning the selectors off
lasts until the next interface reload. Incoming messages, website
display settings, faction colors and custom events are unchanged.

Wait for the Connected message before sending a ping. You can ping
more than once without reconnecting. On a timeout, the client closes
the connection and reports an error. It does not retry a failed connection on its own. Automatic login is
a separate setting and is off by default.

### Test a targeted player's character ID

In VO, target another player and run `/skynet test target`. The probe
compares `GetCharacterIDByName` with the ID found using `ForEachPlayer`.
It checks that `GetPlayerName` agrees with the target name. No Skynet
connection or login is needed, and nothing is sent or saved.

Have the other player run `/skynet account character` and compare the
ID with both IDs shown by your target probe. Repeat after a sector
change and after the target logs out and back in. Agreement between
the two local lookups alone does not prove that the ID is permanent.
If the target is not ready yet, select the player and try again.

### Test game account login

Start the local development server with a test database. Create a disposable
development account using the desktop test client, or use an existing local
test account. Do not use your website password or your VO password.

Enter the game as a character, then run:

```text
/skynet server reset
/skynet connect
```

Wait for Connected, then run (replace these example credentials with your
own disposable local test credentials):

```text
/skynet account login LocalPilot testpassword
/skynet account
/skynet account logout
/skynet account
```

The server associates the current VO character automatically. A successful
login prints the character name. Logout leaves the TCP connection open.
The plugin requires a server that supports permanent VO character IDs
(schema 18 or later). If a legacy character needs linking, run
`/skynet account character` and ask the Skynet administrator to confirm
the original character ID on the website. The plugin refuses a login
reply that does not confirm the same VO character ID.
Login failure does not disconnect a working connection, so you can try
again. Closing the connection or leaving the game clears the account state.

### Connect to the public Skynet server

Create your website and separate game credentials at
https://skynet.intergalactic-trade.org/. Disconnect from the current
server first, if connected. In VO, run:

```text
/skynet server set skynet.intergalactic-trade.org 6736
/skynet connect
```

Wait for Connected and log in using your game username and password,
not your website password. Public game login requires a website-managed
account. A manual login with supplied credentials does not save them.

### Saved game credentials and automatic login

To avoid typing your game credentials every time, save them once:

```text
/skynet account set LocalPilot testpassword
/skynet account auto on
/skynet server auto on
```

Use the game credentials for your selected server instead of the examples. With
both automatic preferences on, the plugin connects and logs in when you
enter the game. It waits until the current character name and permanent ID are available.
It attempts login once per connection; a failed login or manual logout
does not cause another automatic login on that connection.

You can use `/skynet account login` with no arguments to log in with the
saved credentials. Use `/skynet account auto off` to stop automatic login.
`/skynet account clear` removes the saved credentials and turns off
automatic login without ending an active session.

The account record is stored in VO's settings (section `skynet`, key
`account_v1`). It includes the saved server address, username, game
password and auto-login preference. Changing the server does not send
the saved credentials to the new address. They become available again
if you return to the original endpoint. Saving new credentials replaces
the previous record.

The password is reversibly encoded, not encrypted. Anyone who can
read the VO configuration can recover it. Never save a website password
or a VO password here. VO may also retain commands in its own history.
The command joins password words with single spaces; the Lua API can
accept the exact password string. The core does not print or publish
the password.

### Server-backed plugin preferences

After logging in, the plugin automatically reads the preferences stored
on the server. Run:

```text
/skynet settings
/skynet settings refresh
```

The first command shows the current snapshot. The second requests
fresh values. Website changes notify the connected plugin and it
refreshes automatically. The snapshot is only kept in memory for
the current login. It is cleared on logout or disconnect.

The initial preferences are public and alliance chat display (account
wide), and target-standing display (per character). The core makes
these values available for interface plugins. Automatic displays use
these preferences only for the game's chat window. Chat messages still
reach interface plugins through the MESSAGE event when their native
chat display is off. An explicit command still works if its automatic
display preference is off. No UI toolkit is required. Settings are
changed on the website.

### Alliance presence

After a successful Skynet game login, the core reports your current
sector. It sends an update when the sector changes, not on a timer.
Repeated events for the same sector do not send extra requests.
If you change sectors while a report is pending, the core sends the
latest sector when the earlier reply arrives.

Run `/skynet presence` to see which alliance characters are online
and their current reported sectors. On a server with live presence,
the core subscribes after login and keeps a small roster in memory.
The server sends changes as they happen. The command displays that
roster without a new network request. Older servers still support
the manual list command. Use `/skynet presence refresh` to request a
fresh subscription after an error.

The server checks your alliance and `presence_read` permission before
subscribing. Permission and membership changes clear the roster and
check access again. A character with no known location is shown as
"Unknown sector". Presence is not a location history.

Your own location is reported even if you are not in an alliance.
Only members of your current alliance with permission can read it.
Logout, disconnect and closing VO remove your session's presence
from the server. No location reports or lists are saved by the client.

#### Alliance presence HUD

The alliance presence panel is enabled by default and appears on
your flight HUD when the live roster is ready. It shows up to six
other online characters
and their current sectors, with a count if more are online.
Guild tags and character names use the game's faction colors.
Sector names use their own faction colors when known; otherwise
they use the normal panel text color.
Unknown locations remain marked as unknown. Your own character
is left out because you already know your location.

Use `/skynet presence hud off` to remove the panel,
`/skynet presence hud on` to show it again,
`/skynet presence hud toggle` to switch it on or off, and
`/skynet presence hud status` to check its state. It starts on
each time the interface loads.

The panel uses the live roster in memory. It adds no network
requests or timers. If access is lost, the panel hides and clears
its contents. It uses passive native HUD widgets, never a dialog
or input control, so it does not take focus away from the game.
It does not change game map colors or notes.

### Alliance sightings

A sighting means an alliance member saw another player in a sector.
The player does not need Skynet or a Skynet account. A sighting is
not a guaranteed live location. Sightings expire after 30 seconds
unless an alliance member sees the player again.

On a supported server, the core checks your reporting and receiving
permissions at login. It checks for players when you change sectors
or players enter or leave your sector. It skips your own character,
NPC names beginning with *, and contacts it cannot identify. It
rechecks visible contacts every 10 seconds and renews their sightings.
New contacts are reported promptly. Renewals stop when a contact leaves.
Reports are batched when the server supports it and sent only to
allowed members of your own alliance.

Use `/skynet sightings` to check grants and see recent reports,
including the sector, report age and observer. Use
`/skynet sightings probe` to check which local contacts VO exposes.
The sightings panel is enabled by default for members with
permission to receive sightings. It shows up to six recent players
on the flight HUD, newest first, with their guild tags, faction colors,
sector, age, and known ally or KOS status. Renewals update the age
without moving the row. Newly seen players or players spotted in a
different sector move to the top. Known colors stay visible when a
renewal has missing appearance data.

The panel removes expired rows on its own. It leaves out your own
character and players whose locations are already shown in the
alliance presence HUD. Other sightings stay visible, including
alliance members whose live locations are not shown.

Both HUD panels sit side by side between the radars, with alliance
presence on the left and sightings on the right. Either panel can
be turned off on its own; the remaining panel stays centered.
Use `/skynet sightings hud off`, `on`, `toggle`, or `status` to
control the sightings panel.

### Automatic asteroid scans

While logged into Skynet as your current VO character, scan an asteroid
with your normal in-game scanner. The core listens for VO's
`TARGET_SCANNED` event and sends the recorded ores, sector ID, and object
ID to Skynet. You do not need a PDA plugin or another command to submit
the scan.

- Mineral scans work with or without a temperature reading. Temperature-only,
  cargo, failed, and unrecognized scans are ignored. Temperature is not
  sent to the server.
- The scan event and current radar selection must agree on the target.
- Repeated scans of the same rock with the same ores are not sent again
  just because the temperature changed.
- Skynet queues up to 32 scans while a request is busy. It sends one at
  a time and replaces a queued scan if the same rock is scanned again.
  A lost connection, logout or access change discards unsent scans.
  Rejected scans are not retried automatically.
- The server picks the collection and checks permissions. Existing
  public rocks are updated publicly; otherwise alliance members need
  asteroid write permission for their alliance's collection. Characters
  without an alliance add to the public collection. The client never
  sends a scope or alliance ID and never retries a denied scan as public.
  Alliance contribution offers and public contributions remain separate
  server-side actions.

A successful server reply prints the collection, sector and object ID.
Use `/skynet scans` to see the queue, latest capture, and last server
result for this login. A duplicate capture does not prove the first
submission was saved; check the server result. If a real
mineral scan is not accepted, run `/skynet scans probe` and share the
output. It shows the latest scan event, including rejected events, and both
sets of IDs when available, without sending a new scan. The scan text
format is based on the old Flyboy and Skynet2 plugins and the mineral
scanner display. In-game submission still needs a live check.

### Alliance standings and warranties

Use a server running schema 21 or later. After logging in, the client
loads the current alliance's standing and warranty records into memory.
Run `/skynet standing` to see whether the complete cache is ready.
If your character has no alliance or cannot read standings, the status
will be unavailable. Joining an alliance or changing permissions will
refresh it automatically.

Target another player with a confirmed VO ID. If you are allowed to
edit standings and warranties, try:

~~~text
/skynet standing set kos Test pilot
/skynet standing target
/skynet warranty grant 120
/skynet standing target
/skynet warranty revoke
/skynet standing remove
~~~

Wait for each request's result before the next edit. The target command
uses local data and does not send a lookup request. Protection overrides
the base standing until it expires. A grant adds seconds to an active
warranty, or starts a fresh warranty if expired. If the result of a
grant is lost, check the warranty before retrying.

The client reads server timestamps and estimates remaining time using
VO's game clock, when available. It does not claim that a warranty is
active or expired when that clock cannot be read. The cache is cleared
on logout, disconnection or loss of access.

When **Show target standing** is enabled for your character on the
website, known player targets show their standing in the native flight
HUD, below the ship type in a separate SKYNET section. The heading is
amber, the standing uses its usual color, and active warranties show
a local countdown (for example, `Warranty: 00:02:00`). Protection
takes precedence over the base standing. The section uses the game's
target font, including the blank separator line. The countdown row is
shown only while a warranty is active. The whole section hides when
there is no known standing or active warranty. It does not replace
or change the game's existing rows.

If the native HUD is not available or has an unfamiliar layout, the
plugin uses the existing short chat notice, such as
`[Skynet] Other Pilot: KOS`. Unknown players and NPCs are silent.
The HUD and chat read the same local cache; neither sends a lookup
request. Chat notices do not repeat for unchanged standings and do not
run a countdown timer. The manual `/skynet standing target` command
still works with automatic display disabled. Neither display includes
the numeric VO ID; diagnostic commands can show IDs when needed.

Character names use the game's own faction color. If the character
has a guild, the guild tag appears before the name, for example
`[ITO] Other Pilot`. The rest of the chat line keeps its usual color.
If VO cannot provide faction data, the name is white; if the guild
tag is unavailable or empty, the brackets are omitted. This uses
local VO data and does not require a server update for target display. Run
`/skynet test faction` to check the three native faction colors and
your current character's display, plus the faction and guild confirmed
by the server on login. On each login, the plugin sends the
current faction ID and guild tag, when known. A schema 22 server saves
them for the website and remote displays; older servers ignore them.

### Server settings

The default address is `127.0.0.1:6736`. Change it without editing
the plugin:

```text
/skynet server set 127.0.0.1 6737
/skynet server
```

Use the address and port of the Skynet server you trust. IPv4
addresses and host names are accepted. Disconnect first if a connection
is active. Settings are saved together using VO's built-in
`gkini.ReadString` and `gkini.WriteString` configuration API
(section `skynet`, key `server_v1`). They load when the core starts
and are shared across characters. The server and automatic connection settings are separate from the
account record.
Use `/skynet server reset` to go back to the local default. Changing
settings does not connect or reconnect.

### Automatic connection

Run `/skynet server auto on` once to enable automatic connection.
The preference is saved in the same VO configuration section
(`skynet`, key `auto_connect_v1`). When a character enters the game,
SkyNet makes one connection attempt to the saved server. If the
character is already in the game when the option is enabled or the
interface reloads, SkyNet attempts to connect then as well.

Use `/skynet server auto` to check the preference and
`/skynet server auto off` to disable it. Turning it off does not
close an open connection. Manual disconnect stays disconnected
until a new game session or an explicit connection request. A
failed connection is not automatically retried. If the saved
server address is invalid, automatic connection is skipped.

The game transport is plain TCP, not TLS. Someone who intercepts it can
read game credentials and messages. Never use your website password, VO
password or a password from another service as a Skynet game password.

The same setting also enables a SKYNET section in VO's native
character information window (K). It uses the character shown in
that window, not the current flight target. A confirmed player in
radar range shows the base standing and remaining warranty in the
game's own dark subframe. It may show Unknown or None only when the
local alliance cache is ready. It hides for NPCs, unsafe identity
matches, unavailable data, or a disabled setting. The game's own
buttons and data are unchanged.

Authorized alliance members can use Ally, Neutral, KOS and Clear
to edit the base standing. These buttons do not change a warranty.
Clear also removes the standing note; the other three preserve it.
Grant... opens a small native amount and unit chooser under the
warranty row. Choose a positive whole number of seconds, minutes,
hours or days, then confirm. This adds time to active protection,
or starts a new warranty. Cancel sends nothing. Revoke removes the
warranty without changing the base standing.

The editor checks the alliance's permissions with an alliance status
request when needed. It does not request standings for each target.
Buttons stay disabled until the appropriate permission is known,
and each edit checks the displayed character and current alliance
again. The server confirms and authorizes each write. The displayed
values change when the local cache receives the server's update.
If the native editing controls are unavailable, the read-only
section can still work.

Chat messages have an orange [Skynet] label, white normal text, and red
error text. This uses VO's existing chat window, not RmlUi or IUP.

See the [client API](docs/client-api.md) and [transport details](docs/transport.md).

On a machine with Lua, run from the root of the repo:

```sh
lua tests/run_json_probe.lua
lua tests/transport_probe.lua
lua tests/mock_vo.lua
lua tests/mock_native_chat.lua
lua tests/mock_native_target.lua
lua tests/mock_native_charinfo.lua
lua tests/mock_presence.lua
lua tests/mock_sightings.lua
lua tests/mock_native_presence_hud.lua
```

Or use `texlua tests/run_json_probe.lua` if you have TeX Live. The command
`lua tests/mock_vo.lua` checks the plugin entry point with a fake VO API.
`lua tests/mock_native_chat.lua` checks the optional chat adapter,
including route isolation, deferred clearing, screen changes and cleanup.
The native target and character-info tests check identity, UI ownership,
countdowns, account changes, dialog reuse and teardown.
CI also runs a pinned external JSONTestSuite corpus using the restricted
loader. This is a developer test only, not a player dependency.
Read [the evaluation](docs/json-evaluation.md) for the results
and known limits.

## Dependencies

The libraries are included with the plugin. Players do not need to
install them separately. See [TCP's source details](TCP/UPSTREAM.md)
and [Lunajson's source details](JSON/UPSTREAM.md) for the pinned versions.

## Design

The core owns TCP communication, JSON messages, RPC calls, and the
game session. Slash commands use the same session as the public API for optional
interface plugins. The core will never depend on a graphical interface.

The server wire protocol is documented at
https://github.com/haxmeister/VO-Skynet-Server/blob/feature/server-foundation/docs/api.md.
