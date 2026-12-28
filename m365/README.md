# m365

Email signatures for the Patchwork mailboxes in Exchange Online.

| File | Contents |
|---|---|
| `Set-Signatures.ps1` | Adds the signatures to each mailbox. Supports `-WhatIf`. |
| `signatures/*.html` | The four designs. `{{name}}`, `{{pronouns}}`, `{{title}}` and `{{email}}` come from `../ad/org.json`. |
| `../tests/m365/run.ps1` | A test with fake Exchange commands. `nix flake check` runs it. |

Each person can pick a design in Outlook. The script does not change a signature that the person made.

## Run it

You need the ExchangeOnlineManagement module and an Exchange admin role.

```powershell
Connect-ExchangeOnline
./Set-Signatures.ps1 -Identity mayonej -WhatIf   # read what it would do
./Set-Signatures.ps1 -Identity mayonej           # one mailbox first
./Set-Signatures.ps1                             # everybody
```

Look at the first mailbox in Outlook before you run it for everybody. Add `-MakeDefault` to use Running stitch for new mail and Reply thread for replies.

## If Exchange does not keep the signatures

Microsoft lists the settings for named signatures but does not document them. The script reads each mailbox back and stops if they are not there. Then there are two choices:

- Each person copies a design from the signature page into Outlook.
- Turn off roaming signatures for the tenant and use `-Single seam`. This is documented, but it gives one design, replaces the mailbox signature, and works in Outlook on the web and new Outlook only.

## A new person

Add the person to `../ad/org.json` with `aliases`, and `pronouns` if they want them shown. After the account has a mailbox, run `./Set-Signatures.ps1 -Identity <sam>`. The signature shows the first alias, or the username if there is no alias.
