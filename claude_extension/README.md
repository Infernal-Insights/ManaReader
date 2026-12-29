# Mana Server for Claude Desktop on Windows

Use Claude to suggest titles for a selection in Mana Server. This optional extension runs inside Claude Desktop using its built-in Node.js runtime. It needs no API key, npm packages, cloud storage or account access from Mana Server.

## Install the preview

1. In Claude Desktop, open **Settings → Desktop app → Extensions → Manage**. In some versions, open **Settings → Extensions**.
2. Select **Advanced settings → Install Extension…** and choose `ManaServer.mcpb`. This is an unsigned preview. Install only a copy you trust. A managed account may restrict custom extensions.
3. Confirm that the Mana Server tools are enabled. See [Anthropic's instructions for installing custom extensions](https://support.claude.com/en/articles/10949351-getting-started-with-local-mcp-servers-on-claude-desktop).

## Review a batch

1. Select up to 12 books in Mana Server. Choose **Suggest titles** and **Claude Desktop**.
2. Paste the temporary request into a new Claude Desktop chat on the same PC. Leave the Mana Server dialog open. Review the request and allow the two tool calls.
3. Check the proposals in Mana Server. Approve, edit or dismiss each change. The extension cannot approve changes or rename files.

Claude receives the selection's filenames and title instructions. Those can reveal personal information and may remain in your Claude conversation. Claude plan limits apply. Use the local model in Mana Server if you want to keep filenames on this PC.

The temporary code authorizes one selection for up to ten minutes. Keep it private. It expires on submission, cancellation or timeout. The extension communicates only with Mana Server on `127.0.0.1`, on ports 49520 through 49529. It has no tool to list other books or read pages. If the code expires, request a new batch in Mana Server.

## Build and test

Build and test the extension from the repository root.

```powershell
python claude_extension/pack.py
node --test claude_extension/server.test.cjs
flutter test test/claude_batch_test.dart
```

The build writes `preview/ManaServer.mcpb`, a [desktop extension bundle](https://github.com/modelcontextprotocol/mcpb/blob/main/MANIFEST.md) containing the manifest, server and existing Mana Server icon. Use the official `mcpb validate` command on the unpacked bundle to check its manifest and icon. Private previews need to be reinstalled when updated.

The Dart tests exercise the extension and Mana Server listener together when Node is available. They use synthetic filenames and require no Claude account or network access beyond loopback.
