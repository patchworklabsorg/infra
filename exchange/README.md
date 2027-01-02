# exchange

The shared `patchworklabs.org` addresses in Microsoft 365 (Exchange Online). `setup-shared-addresses.ps1` is the source of truth for them. The addresses of people come from `ad/org.json` (see [`../ad/README.md`](../ad/README.md)).

| Kind | What it is |
|---|---|
| Shared mailbox (`$SharedMailboxes`) | One mailbox that several people open, for example `receipts@`. |
| List (`$Lists`) | Mail goes to the inbox of each member, for example `board@`. |
| Catch-all rule | Sends mail for an unknown address to `catchall@`. |

## Run it

You need PowerShell 7 and the `ExchangeOnlineManagement` module. Sign in with the Microsoft 365 admin account, not with a daily account.

```powershell
Connect-ExchangeOnline -UserPrincipalName <admin>@<tenant>.onmicrosoft.com
./setup-shared-addresses.ps1                    # dry run: reads only, prints WOULD lines
./setup-shared-addresses.ps1 -Apply             # create and update
./setup-shared-addresses.ps1 -CatchAll -Apply   # the same, and refresh the catch-all rule
```

- The dry run is the default. Read it before each `-Apply`.
- You can run the script again. It adds what is missing. It reports an extra member and does not remove it.
- `-DmarcAutomationAddress` is an outside address that also gets the DMARC reports. It is a personal address and this repo is public, so do not write its value here. Without the parameter, the script does not change that member, and reports it if it is there.

## The catch-all rule

The rule holds an explicit list of the addresses that exist. It does not update itself. **After each new person, alias, shared mailbox or list, run the script with `-CatchAll -Apply`.** If you do not, mail to the new address goes to `catchall@`.

The accepted domain must stay "Internal relay" while the rule is in use. With `-CatchAll`, the script stops if it is not.

Limits:

- The rule is for mail from outside only. If a person in Patchwork writes to an unknown address, the message does not go to `catchall@`.
- The exception applies to the whole message. If a message goes to a known and an unknown address, the known address gets it and `catchall@` does not.
- Each address adds two patterns to the rule, and Exchange limits the size of a rule. If the rule gets too big, the script prints `FAILED` and the rule keeps the old list. Mail to newer addresses then goes to `catchall@`.
