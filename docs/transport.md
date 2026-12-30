# SkyNet transport

The core plugin uses TCP and U32BE messages. UI plugins are not needed.
The bundled TCP library is unchanged. It handles the raw socket, partial
writes, and a bounded send queue. The Lua framer handles the incoming
byte stream. The JSON codec handles content; it never parses a partial
frame.

## Wire format

Each message consists of a four-byte unsigned big-endian payload length
followed by that many UTF-8 JSON bytes. The length excludes the header.
The maximum payload is 65,536 bytes, including any JSON whitespace, in
either direction. This matches Linux::Event's native U32BE framer on the
server and desktop.

For example, `{"action":"system.ping"}` is 24 bytes, and its four header
bytes are `00 00 00 18` in hex. There is no trailing delimiter.
All clients must use the same format; the old newline protocol is not
compatible. See the [server API reference](https://github.com/haxmeister/VO-Skynet-Server/blob/feature/server-foundation/docs/api.md).

## Separation of work

- `TCP/client.lua` owns raw TCP connections and queued writes.
- `Skynet/u32be.lua` generates a header, retains incomplete headers and
  payloads, and extracts complete messages. An oversized length is
  rejected as soon as the header is complete.
- `JSON/lunajson/adapter.lua` encodes and decodes complete JSON documents.
- `Skynet/transport.lua` checks the message object and action, connects
  the framer to TCP, and reports connection, message and close events.
  It closes on malformed incoming messages, framing errors, or broken
  connections. EOF in the middle of a frame is an error.
- `Skynet/settings.lua` reads and saves the configured server using VO's gkini API.
- `Skynet/session.lua` owns a persistent connection, request tracking,
  timeouts and the events used by the core API.
- `Skynet/standings.lua` validates paged alliance snapshots, owns the
  in-memory ID-keyed standings cache and applies revisioned changes.
- `Skynet/target_notice.lua` uses the local standings cache and character
  settings to show compact target notices, without any network requests.
- `Skynet/appearance.lua` reads native faction colors and guild tags.
- `Skynet/output.lua` formats normal, character and error messages for VO's chat.

The transport uses a one MiB TCP output queue limit. It does not retry
writes; a successful send means the data was accepted by TCP, not that
the server has received it. A new connection uses a new parser so old
partial messages cannot be reused.

The transport's `new(callbacks)` returns an internal connection object
with `Connect(host, port)`, `Send(message)`, and `Disconnect()` methods.
Callbacks are `onConnect(client)`, `onMessage(client, message)`, and
`onClose(client, reason, failed)`. State is disconnected, connecting, or
connected. There is one close callback per attempt. The session uses
this internal object; other plugins should use the [public client API](client-api.md).
The session also owns game login and the background preference and standing reads.

## Test in the game

Install the updated core, restart VO, and use:

- `/skynet help` (or `/skynet`): show available commands.
- `/skynet test json`: JSON compatibility and policy checks.
- `/skynet test framing`: U32BE framing checks; no socket is opened.
- `/skynet server`: show the saved server address and port.
- `/skynet server set <host> <port>`: change and save the destination while disconnected.
- `/skynet server reset`: restore the default `127.0.0.1:6736`.
- `/skynet server auto [on | off]`: view or save the automatic connection preference.
- `/skynet connect`: connect to the saved server.
- `/skynet status`: show the connection state and pending requests.
- `/skynet ping`: send system.ping and receive system.pong on the existing
  connection. Repeat without reconnecting.
- `/skynet account`: show the connection's account status.
- `/skynet account character`: show the current VO character name and permanent ID.
- `/skynet account set <username> <password>`: save game credentials for the current endpoint.
- `/skynet account clear`: remove the saved login.
- `/skynet account auto [on | off]`: view or set automatic login.
- `/skynet account login [<username> <password>]`: authenticate a game session
  using the saved or supplied credentials and the current VO character.
- `/skynet account logout`: clear the game login without closing the socket.
- `/skynet disconnect`: close a connection or cancel a connection attempt.

The current session has 10-second connection and request timeouts.
The connection closes on a request timeout to prevent confusion with
late replies. Connection attempts and requests are never retried
by the core. Nothing connects automatically when a player loads the
plugin unless automatic connection is enabled and the player is in
the game. If automatic login is also enabled and matching credentials
are saved, the core makes one login attempt per connected session. Plain TCP
is not encrypted. Public login requires a website-managed account. Use only
the game credentials for the selected server, never the website or VO
password. Players can explicitly
save them using VO's settings; this does not encrypt them. The saved
login is tied to the configured endpoint. The core resets its account
identity when the connection closes.

## Developer tests

Run from this repository's root with a normal Lua interpreter:

```sh
lua tests/run_json_probe.lua
lua tests/transport_probe.lua
lua tests/mock_vo.lua
```

The local tests use a fake native TCP socket and the actual bundled TCP,
framer and JSON code with VO-like global restrictions. They cover
fragmented headers/payloads, multiple frames per read, UTF-8 byte
lengths, NUL bytes, maximum sizes, invalid frames, partial writes,
backpressure, truncated EOF, disconnects, stale callbacks, and the
command path. Lua 5.1, 5.3 and 5.4 passed all 10 framing checks and 14 transport
checks. [Client CI](https://github.com/haxmeister/VO-Skynet-Client/actions/runs/52170833435)
also passed the JSON regression tests and mocked commands. The
[server and desktop CI](https://github.com/haxmeister/VO-Skynet-Server/actions/runs/52170483981)
passed all 1,690 server and 447 headless desktop tests. The RmlUi
view test was skipped because that library was not installed. The live
transport test later passed, as recorded below.

### VO test: deferred module load failed

The game loaded the updated plugin and registered both commands. The
framing and ping commands then reported that their plugin-relative Lua
files could not be opened. The files are present in the Git tree.
This suggests relative file resolution is tied to initialization rather
than later command callbacks. To avoid that dependency, all modules and
test probes are now loaded and retained while `main.lua` initializes,
like the previously working JSON probe. The mock game rejects any
attempt to use plugin-relative dofile after initialization. The local
framing, transport, and ping mock tests pass with this restriction.
A new actual game test is required.

### VO test: framing and live ping passed (2026-12-27)

The next test in the real game confirmed that loading modules during
initialization fixed the command failures. The log reported:

```text
[Skynet] U32BE framing: 10 passed, 0 failed
[Skynet] Connecting to 127.0.0.1:6736
[Skynet] TCP connected
[Skynet] system.ping sent
[Skynet] system.pong received: PASS
[Skynet] TCP disconnected
```

This proves that the plugin can send and receive length-prefixed JSON
through VO's native TCP API to the updated server, including NUL bytes
in the frame header. The one-shot connection closed normally. This test predates the
persistent session, which requires its own in-game test. Login is
still a future step.
