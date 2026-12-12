# Local MCP connection

The Mac app can optionally expose a read-only Model Context Protocol endpoint
for a locally running assistant. It is off by default, binds to loopback only,
and requires a revocable bearer credential stored in the macOS Keychain. It
does not advertise on the LAN, host on iPhone/iPad, or create a second
SwiftData/CloudKit store.

The endpoint is Streamable HTTP at `http://127.0.0.1:<port>/mcp`. The Mac app
must be running and awake. Configure the client with the port and the token
shown by the app's Connections > AI assistants (MCP) settings. Never paste the
token into a URL or commit it. Disable the connection or revoke the credential
when it is no longer needed.

This local bearer setup is intended for compatible local MCP clients. ChatGPT
does not connect directly to localhost; use its supported Secure MCP Tunnel
only when the account/workspace offers it, and do not expose this listener
through an unauthenticated relay. The current MCP specification defines
Streamable HTTP and OAuth discovery for HTTP servers; this app's local setup
uses explicit user authorization and a Keychain token, so external clients
requiring OAuth discovery may not connect.

The initial transport accepts MCP JSON-RPC lifecycle messages and tool
discovery. Household-scoped read tools are added by the domain integration and
must continue to enforce the selected household and permissions.
