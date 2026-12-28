# m365

Email signatures for the Patchwork mailboxes.

| File | Contents |
|---|---|
| `signatures/*.html` | The four designs. `{{name}}`, `{{pronouns}}`, `{{title}}` and `{{email}}` come from `../ad/org.json`. |
| `Set-Signatures.ps1` | Fallback: sets one design on mailboxes. |
| `../tests/m365/run.ps1` | A test with fake Exchange commands. `nix flake check` runs it. |

## Add a signature

Each person does this, also a new person after they get a mailbox:

1. Open the [signature page](https://claude.ai/artifact/FahPoy34WC9RejxWzTdVKN). It is private, so its owner (Jasper) must share it with the person first.
2. Pick your name, or type your details.
3. Press Copy signature on the design that you want.
4. In Outlook, open Settings, Accounts, Signatures. Make a new signature, paste, and save. Repeat for each design that you want.

## Why an admin cannot do this

Exchange Online has the settings `SignatureName` and `SignatureHtmlBody`, which look like they add named signatures. We tested them on 2026-12-28. Exchange keeps one signature for each mailbox, and each write replaces the last one. `Get-MailboxMessageConfiguration` returns that one signature for every name.

`Set-Signatures.ps1 -Design seam` sets that one signature. It works only when roaming signatures are off for the whole tenant, it replaces the mailbox signature, and it covers Outlook on the web and new Outlook only.
