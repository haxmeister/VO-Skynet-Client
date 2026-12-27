# SkyNet core client API (version 1)

The core plugin owns the connection. An optional IUP or RmlUi plugin
can use its Lua functions and listen for game events. It does not
need to open its own socket or load the bundled libraries.

This is a local development API. It connects to `127.0.0.1:6736`
using plain TCP and U32BE frames. Login and character selection
are not wired to game commands yet. Do not send real passwords.

## Functions

The core publishes a global table called `SkynetClient` when it loads.
Check its `version` field (currently `1`). Use dot syntax when calling
its functions; they do not take a self argument.

| Function | Return value |
| --- | --- |
| `SkynetClient.Connect()` | true if an attempt started, or nil and an error if rejected |
| `SkynetClient.Disconnect()` | true, or nil and an error if there is no connection |
| `SkynetClient.Status()` | A new table with the connection state, connection ID (if active), host, port and pending request count |
| `SkynetClient.Request(message, reply_action)` | A local request ID, or nil and an error if rejected |
| `SkynetClient.Print(message)` | Prints an orange label and white text |
| `SkynetClient.PrintError(message)` | Prints an orange label and red text |

A successful Connect return does not mean the socket is connected
yet. Wait for the connected state. Both connecting and connected
attempts can be canceled. No connection is opened on plugin load.
Logout and interface unload close the socket.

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
| `SKYNET_CLIENT_STATE` | state, connection_id, host, port, pending; reason and failed on disconnect |
| `SKYNET_CLIENT_MESSAGE` | connection_id, action, message (decoded server object) |
| `SKYNET_CLIENT_REQUEST_RESULT` | connection_id, request_id, action, reply_action, received, message when received or reason on failure |

Connection states are `disconnected`, `connecting` and `connected`.
IDs are local to this run of the core. Use connection IDs to
distinguish events from old connections. An API call may produce
events before it returns (for example, a synchronous socket error).
The state event is sent after the core has changed its state.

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

UI plugins that load later should also read `Status()` rather
than relying only on a READY event. Keep the interface separate;
the core does not require either UI toolkit.

## Chat output

The core uses VO's native chat color codes. Normal and error text
share the orange `[Skynet]` label (#FF7E00). Normal text is white
(#FFFFFF) and error text is red (#FF0001). The color returns to
white at the end of the line. Control characters in message text
are replaced with spaces to keep text from inserting color codes
or extra chat lines.
