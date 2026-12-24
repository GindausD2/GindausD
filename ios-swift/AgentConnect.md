# Agent Connect developer preview

Only a Debug Mac build includes this local Codex review sheet. Run `bash scripts/generate-project.sh` from `ios-swift` to generate the Debug property list with a transport exception limited to the loopback address 127.0.0.1. Release builds retain manual draft transfer and use the original property list. WebSocket support and named permission profiles are experimental. No provider credential or sign-in flow belongs in Max.

1. Use a trusted, clean copy of one project under your home directory. Exclude secrets, symlinks, project configuration and untrusted instructions. In a separate, isolated Codex environment, keep MCP servers, plugins, apps, hooks and external integrations disabled. The local server is trusted and enforces the sandbox. The client cannot audit code running inside the server.
2. Start your own already authenticated Codex app-server using a fresh, random, owner-readable capability token file outside the workspace. Use at least 32 random bytes encoded as hex. Verify the listener is yours before entering its token. Never paste a provider API key or ChatGPT credentials.

```sh
codex app-server --listen ws://127.0.0.1:4500 --ws-auth capability-token --ws-token-file "$TOKEN_FILE"
```

3. Accept a draft from the Watch, iPhone or iPad in **Device requests** on the Mac, open the local review sheet, enter the exact absolute project path and paste the token. Approve only after checking the text and project. A model request may incur charges and disclose code to the configured provider. Stop requests an interrupt. If confirmation fails, inspect your local server before retrying. Stop the dedicated server and retire its token after use.

The client requests a fresh profile that allows only project reads and disables tool networking. It checks the server's active profile, read-only sandbox, network flag, approval mode, ephemeral thread and workspace before sending the draft. It denies every server-initiated approval request. Missing or incompatible fields block review. There is no automatic execution from Watch, write access request or persistent token store.

See [Codex app-server](https://developers.openai.com/codex/app-server/). Compare installed experimental schemas with the client using `codex app-server generate-json-schema --experimental --out /path/to/empty/folder`. Swift fixtures cover the protocol. A signed Mac and compatible local server are still required to verify real end-to-end review and interruption.
