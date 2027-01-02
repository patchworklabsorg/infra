<#
.SYNOPSIS
  Creates the shared patchworklabs.org addresses in Exchange Online.

.DESCRIPTION
  With no switch, this script changes nothing. It prints what it would do.

    ./setup-shared-addresses.ps1                      dry run
    ./setup-shared-addresses.ps1 -Apply               create and update
    ./setup-shared-addresses.ps1 -CatchAll            dry run, with the catch-all rule
    ./setup-shared-addresses.ps1 -CatchAll -Apply     also create or refresh the catch-all rule

  You can run it again. It adds what is missing. It reports extra members and
  access, and does not remove them. The one exception: it replaces send as with
  send on behalf on the shared mailboxes. It never deletes a mailbox or a list.

  Run -CatchAll only when MX points to Microsoft. Run it again each time you add
  a person, an alias or a list. If you do not, mail to the new address goes to
  the catch-all mailbox.

  Connect first:
    Connect-ExchangeOnline -UserPrincipalName <admin>@<tenant>.onmicrosoft.com

.PARAMETER DmarcAutomationAddress
  Outside address that also gets the DMARC reports. Not written in this file,
  because it is a personal address. Leave it out to skip it.
#>
[CmdletBinding()]
param(
  [switch]$Apply,
  [switch]$CatchAll,
  [string]$DmarcAutomationAddress
)

$ErrorActionPreference = 'Stop'
$Domain = 'patchworklabs.org'

$J = "mayonej@$Domain"
$K = "klukask@$Domain"
$D = "petrarcad@$Domain"
$A = "sidwaa@$Domain"

# One mailbox that several people open. Members can read it and send on behalf
# of it, for example "Jasper Mayone on behalf of Receipts".
# InboxCopy also puts a copy in that inbox. Exchange takes one address only, so
# to copy mail to two people, use a hidden list.
$SharedMailboxes = @(
  @{ Name = 'accounts'; Display = 'Accounts'; Members = @($J); InboxCopy = $J }
  @{ Name = 'catchall'; Display = 'Catch-all'; Members = @($J); Aliases = @('hello', 'patchwork'); InboxCopy = $J }
  @{ Name = 'conduct'; Display = 'Conduct'; Members = @($J, $K); Aliases = @('coc') }
  @{ Name = 'data'; Display = 'Data'; Members = @($J); InboxCopy = $J }
  @{ Name = 'ganymede'; Display = 'Ganymede'; Members = @($J, $A); InboxCopy = "ganymede-copies@$Domain" }
  @{ Name = 'outreach'; Display = 'Outreach'; Members = @($J, $K, $D) }
  @{ Name = 'receipts'; Display = 'Receipts'; Members = @($J, $K); Aliases = @('receiptspwl') }
  @{ Name = 'security'; Display = 'Security'; Members = @($J); InboxCopy = $J }
)

# Mail goes to the inbox of each member.
# Outside: people outside Patchwork can write to it.
# Posters: only these people can write to it.
$Lists = @(
  @{ Name = 'advisors'; Display = 'Advisors'; Members = @($J, $K, $D); Outside = $false }
  @{ Name = 'board'; Display = 'Board'; Members = @($J, $K, $D); Outside = $true }
  @{ Name = 'everyone'; Display = 'Everyone at Patchwork'; Members = @($J, $K, $D, $A); Outside = $false; Posters = @($J, $K) }
  # Not for people to write to. Copies mail for the ganymede@ mailbox to both inboxes.
  @{ Name = 'ganymede-copies'; Display = 'Ganymede inbox copies'; Members = @($J, $A); Outside = $true; NoSendAs = $true; Hidden = $true }
  @{ Name = 'president'; Display = 'President'; Members = @($J); Outside = $true }
  @{ Name = 'secretary'; Display = 'Secretary'; Members = @($K); Outside = $true }
  @{ Name = 'team'; Display = 'Team'; Members = @($J, $K, $D); Outside = $true }
  @{ Name = 'treasurer'; Display = 'Treasurer'; Members = @($K); Outside = $true }
  # A list and not a shared mailbox, because Exchange blocks automatic
  # forwarding from a mailbox to an outside address by default.
  @{ Name = 'dmarc_reports'; Display = 'DMARC Reports'; Members = @($J); Outside = $true; NoSendAs = $true }
  # HackBoston stays in Google. This list sends its mail back there.
  @{ Name = 'hackboston'; Display = 'HackBoston'; Members = @(); Contacts = @('team@hackboston.dev'); Outside = $true; NoSendAs = $true }
)

if ($DmarcAutomationAddress) {
  ($Lists | Where-Object { $_.Name -eq 'dmarc_reports' }).Contacts = @($DmarcAutomationAddress)
}

$script:Changes = 0
$script:Failures = 0

function Invoke-Step([string]$Text, [scriptblock]$Action) {
  $script:Changes++
  if (-not $Apply) { Write-Host "WOULD  $Text" -ForegroundColor Yellow; return }
  try {
    & $Action | Out-Null
    Write-Host "DONE   $Text" -ForegroundColor Green
  } catch {
    $script:Failures++
    Write-Host "FAILED $Text" -ForegroundColor Red
    Write-Host "       $($_.Exception.Message)" -ForegroundColor Red
  }
}

function Write-Report([string]$Text) { Write-Host "REPORT $Text" -ForegroundColor Cyan }

# Primary addresses of recipients that Exchange gives by name. A name that
# Exchange cannot find, for example of a deleted person, stays as it is.
function Get-PrimaryAddresses($Identities) {
  @($Identities | Where-Object { $_ } | ForEach-Object {
      $name = "$_"
      $found = try { Get-Recipient -Identity $name -ErrorAction Stop } catch { $null }
      if ($found.PrimarySmtpAddress) { "$($found.PrimarySmtpAddress)".ToLower() } else { $name }
    })
}

# True for a person, also a deleted one, which Exchange can show as a SID.
function Test-Person($Name) { "$Name" -like '*@*' -or "$Name" -like 'S-1-5-21-*' }

# Exact address lookup. Returns nothing when the address is free.
function Find-Address([string]$Address) {
  Get-Recipient -ResultSize Unlimited -Filter "EmailAddresses -eq 'smtp:$Address'" -ErrorAction Stop |
    Select-Object -First 1
}

function Get-SmtpAddresses($Object) {
  @($Object.EmailAddresses | ForEach-Object { "$_" } | Where-Object { $_ -match '^smtp:' } |
      ForEach-Object { ($_ -replace '^smtp:', '').ToLower() })
}

# ---- Checks before any change ----

if (-not (Get-Command Get-AcceptedDomain -ErrorAction SilentlyContinue)) {
  throw 'Not connected. Run Connect-ExchangeOnline first.'
}
$accepted = Get-AcceptedDomain | Where-Object { "$($_.DomainName)" -eq $Domain }
if (-not $accepted) {
  throw "$Domain is not a domain in this tenant. You are connected to the wrong one."
}
if ($CatchAll -and "$($accepted.DomainType)" -ne 'InternalRelay') {
  throw "$Domain is '$($accepted.DomainType)', not 'InternalRelay'. Exchange then refuses unknown addresses before the catch-all rule sees them."
}
$people = @(@($SharedMailboxes) + @($Lists) | ForEach-Object { $_.Members; $_.Posters } | Where-Object { $_ } | Sort-Object -Unique)
foreach ($p in $people) {
  if (-not (Find-Address $p)) { throw "$p has no mailbox. Give a new person a license first. Remove a person who left from `$SharedMailboxes and `$Lists." }
}

Write-Host ($(if ($Apply) { 'APPLY: this run makes changes.' } else { 'DRY RUN: nothing changes. Add -Apply to make changes.' }))

# ---- Shared mailboxes ----

foreach ($m in $SharedMailboxes) {
  $address = "$($m.Name)@$Domain"
  $found = Find-Address $address
  if ($found -and "$($found.RecipientTypeDetails)" -ne 'SharedMailbox') {
    Write-Report "$address belongs to a $($found.RecipientTypeDetails). Skipped."
    continue
  }
  if (-not $found) {
    Invoke-Step "create shared mailbox $address" {
      New-Mailbox -Shared -Name $m.Name -DisplayName $m.Display -Alias $m.Name -PrimarySmtpAddress $address
    }
    if ($Apply) {
      # A new mailbox is not visible at once.
      foreach ($try in 1..12) { if (Find-Address $address) { break }; Start-Sleep -Seconds 10 }
    }
  }

  $box = if ($found -or $Apply) { Get-Mailbox -Identity $address -ErrorAction SilentlyContinue }
  if ($Apply -and -not $box) {
    Write-Report "$address is not ready yet. Run the script again in a few minutes."
    $script:Failures++
    continue
  }

  $have = if ($box) { Get-SmtpAddresses $box } else { @() }
  foreach ($alias in $m.Aliases) {
    $aliasAddress = "$alias@$Domain"
    if ($have -notcontains $aliasAddress) {
      Invoke-Step "add alias $aliasAddress to $address" {
        Set-Mailbox -Identity $address -EmailAddresses @{ Add = "smtp:$aliasAddress" }
      }
    }
  }

  if (-not $box -or -not $box.MessageCopyForSentAsEnabled) {
    Invoke-Step "keep a copy of sent mail in $address" {
      Set-Mailbox -Identity $address -MessageCopyForSentAsEnabled $true -MessageCopyForSendOnBehalfEnabled $true
    }
  }

  $full = if ($box) {
    @(Get-MailboxPermission -Identity $address |
        Where-Object { $_.AccessRights -contains 'FullAccess' -and -not $_.IsInherited -and (Test-Person $_.User) } |
        ForEach-Object { "$($_.User)".ToLower() })
  } else { @() }
  $send = if ($box) {
    @(Get-RecipientPermission -Identity $address |
        Where-Object { Test-Person $_.Trustee } | ForEach-Object { "$($_.Trustee)".ToLower() })
  } else { @() }
  $behalf = if ($box) { Get-PrimaryAddresses $box.GrantSendOnBehalfTo } else { @() }
  foreach ($p in $m.Members) {
    if ($full -notcontains $p) {
      Invoke-Step "let $p open $address" {
        Add-MailboxPermission -Identity $address -User $p -AccessRights FullAccess -InheritanceType All -AutoMapping $true -Confirm:$false
      }
    }
    if ($behalf -notcontains $p) {
      Invoke-Step "let $p send on behalf of $address" {
        Set-Mailbox -Identity $address -GrantSendOnBehalfTo @{ Add = $p }
      }
    }
    # Send as wins over send on behalf when a person has both.
    if ($send -contains $p) {
      Invoke-Step "stop $p from sending as $address (send on behalf replaces it)" {
        Remove-RecipientPermission -Identity $address -Trustee $p -AccessRights SendAs -Confirm:$false
      }
    }
  }
  foreach ($extra in ($full | Where-Object { $m.Members -notcontains $_ })) {
    Write-Report "$extra can open $address and is not in this script. Not changed."
  }
  foreach ($extra in (@($send) + @($behalf) | Where-Object { $_ -and $m.Members -notcontains $_ } | Sort-Object -Unique)) {
    Write-Report "$extra can send as or on behalf of $address and is not in this script. Not changed."
  }
}

# ---- Lists ----

foreach ($l in $Lists) {
  $address = "$($l.Name)@$Domain"

  foreach ($c in $l.Contacts) {
    $contact = Find-Address $c
    if (-not $contact) {
      Invoke-Step "create a contact for $c" {
        New-MailContact -Name "contact-$($c -replace '[^A-Za-z0-9]', '-')" -ExternalEmailAddress $c
        foreach ($try in 1..12) { if (Find-Address $c) { break }; Start-Sleep -Seconds 10 }
      }
    }
    if (-not $contact -or -not $contact.HiddenFromAddressListsEnabled) {
      Invoke-Step "hide the contact $c from the address book" {
        Set-MailContact -Identity $c -HiddenFromAddressListsEnabled $true
      }
    }
  }

  $found = Find-Address $address
  if ($found -and "$($found.RecipientTypeDetails)" -ne 'MailUniversalDistributionGroup') {
    Write-Report "$address belongs to a $($found.RecipientTypeDetails). Skipped."
    continue
  }
  if (-not $found) {
    Invoke-Step "create list $address (outside mail: $(if ($l.Outside) { 'yes' } else { 'no' }))" {
      New-DistributionGroup -Name $l.Name -DisplayName $l.Display -Alias $l.Name -PrimarySmtpAddress $address `
        -Type Distribution -ManagedBy $J -MemberJoinRestriction Closed -MemberDepartRestriction Closed `
        -RequireSenderAuthenticationEnabled (-not $l.Outside)
    }
    if ($Apply) {
      foreach ($try in 1..12) { if (Find-Address $address) { break }; Start-Sleep -Seconds 10 }
    }
  }

  $group = if ($found -or $Apply) { Get-DistributionGroup -Identity $address -ErrorAction SilentlyContinue }
  if ($Apply -and -not $group) {
    Write-Report "$address is not ready yet. Run the script again in a few minutes."
    $script:Failures++
    continue
  }

  if ($group -and [bool]$group.RequireSenderAuthenticationEnabled -eq [bool]$l.Outside) {
    Invoke-Step "set outside mail for $address to $(if ($l.Outside) { 'yes' } else { 'no' })" {
      Set-DistributionGroup -Identity $address -RequireSenderAuthenticationEnabled (-not $l.Outside) -BypassSecurityGroupManagerCheck
    }
  }

  if ($l.Hidden -and (-not $group -or -not $group.HiddenFromAddressListsEnabled)) {
    Invoke-Step "hide $address from the address book" {
      Set-DistributionGroup -Identity $address -HiddenFromAddressListsEnabled $true -BypassSecurityGroupManagerCheck
    }
  }

  $posters = if ($group) { Get-PrimaryAddresses $group.AcceptMessagesOnlyFromSendersOrMembers } else { @() }
  foreach ($extra in ($posters | Where-Object { $l.Posters -notcontains $_ })) {
    Write-Report "$extra can write to $address and is not in Posters in this script. Not changed."
  }
  foreach ($missing in ($l.Posters | Where-Object { $_ -and $posters.Count -and $posters -notcontains $_ })) {
    Write-Report "$missing is in Posters in this script and cannot write to $address. Not changed."
  }
  if ($l.Posters -and $posters.Count -eq 0) {
    Invoke-Step "only $($l.Posters -join ', ') can write to $address" {
      Set-DistributionGroup -Identity $address -AcceptMessagesOnlyFromSendersOrMembers $l.Posters -BypassSecurityGroupManagerCheck
    }
  }

  $want = @($l.Members) + @($l.Contacts | Where-Object { $_ })
  if (-not $want.Count) { Write-Report "$address has no members in this script, so its mail reaches nobody." }
  $members = if ($group) {
    @(Get-DistributionGroupMember -Identity $address -ResultSize Unlimited | ForEach-Object {
        $e = if ("$($_.RecipientTypeDetails)" -eq 'MailContact') { "$($_.ExternalEmailAddress)" } else { "$($_.PrimarySmtpAddress)" }
        ($e -replace '^smtp:', '').ToLower()
      })
  } else { @() }
  foreach ($p in $want) {
    if ($members -notcontains $p.ToLower()) {
      Invoke-Step "add $p to $address" {
        Add-DistributionGroupMember -Identity $address -Member $p -BypassSecurityGroupManagerCheck -Confirm:$false
      }
    }
  }
  foreach ($extra in ($members | Where-Object { $want -notcontains $_ })) {
    Write-Report "$extra is in $address and is not in this script. Not changed."
  }

  $senders = if ($l.NoSendAs -or $l.Name -eq 'everyone') { @() } else { @($l.Members) }
  $send = if ($group) {
    @(Get-RecipientPermission -Identity $address |
        Where-Object { Test-Person $_.Trustee } | ForEach-Object { "$($_.Trustee)".ToLower() })
  } else { @() }
  foreach ($p in $senders) {
    if ($send -notcontains $p) {
      Invoke-Step "let $p send as $address" {
        Add-RecipientPermission -Identity $address -Trustee $p -AccessRights SendAs -Confirm:$false
      }
    }
  }
  foreach ($extra in ($send | Where-Object { $senders -notcontains $_ })) {
    Write-Report "$extra can send as $address and is not in this script. Not changed."
  }
}

# ---- Inbox copies. After the lists, because one copy goes to a list. ----

foreach ($m in $SharedMailboxes) {
  $address = "$($m.Name)@$Domain"
  $box = Get-Mailbox -Identity $address -ErrorAction SilentlyContinue
  # The address can belong to a person, who must not get a copy rule.
  if ($box -and "$($box.RecipientTypeDetails)" -ne 'SharedMailbox') { continue }
  if ($box -and $box.ForwardingAddress) {
    $copy = Get-PrimaryAddresses $box.ForwardingAddress
    if (-not $m.InboxCopy) {
      Write-Report "$address sends mail to $($copy -join ', ') and has no InboxCopy in this script. Not changed."
    } elseif ($copy -notcontains $m.InboxCopy) {
      Write-Report "$address sends copies to $($copy -join ', '), not to $($m.InboxCopy). Not changed."
    }
    if (-not $box.DeliverToMailboxAndForward) { Write-Report "$address forwards its mail and keeps no copy. Not changed." }
    continue
  }
  if (-not $m.InboxCopy) { continue }
  if ($Apply -and -not $box) { continue }
  Invoke-Step "copy mail for $address to $($m.InboxCopy)" {
    Set-Mailbox -Identity $address -ForwardingAddress $m.InboxCopy -DeliverToMailboxAndForward $true
  }
}

# ---- Organization settings and rules ----

if (-not (Get-OrganizationConfig).SendFromAliasEnabled) {
  Invoke-Step 'let everybody send from their aliases (whole organization)' {
    Set-OrganizationConfig -SendFromAliasEnabled $true
  }
}

$rules = @(Get-TransportRule -ResultSize Unlimited)
foreach ($off in ($rules | Where-Object { "$($_.State)" -eq 'Disabled' })) { Write-Report "the rule '$($off.Name)' is off. Not changed." }

# receipts@ takes only Patchwork mail today. Gift letters come from
# donations@patchworklabs.org through Resend, which Exchange sees as outside
# mail. So the filter checks the sender domain. DMARC covers forged senders.
# SentTo rejects the message for receipts@ only. An "any recipient" condition
# rejects it for all recipients, for example president@ on the same message.
$receiptsRule = 'receipts: Patchwork senders only'
$oldReceipts = $rules | Where-Object { $_.Name -eq $receiptsRule }
if ($oldReceipts -and $oldReceipts.AnyOfRecipientAddressMatchesPatterns) {
  Invoke-Step "limit rule '$receiptsRule' to receipts@" {
    Set-TransportRule -Identity $receiptsRule -SentTo "receipts@$Domain" -AnyOfRecipientAddressMatchesPatterns $null
  }
}
if (-not $oldReceipts) {
  Invoke-Step "create rule '$receiptsRule'" {
    New-TransportRule -Name $receiptsRule -SentTo "receipts@$Domain" `
      -FromScope NotInOrganization -ExceptIfFromAddressMatchesPatterns '@patchworklabs\.org$' `
      -RejectMessageReasonText 'This address accepts mail from Patchwork Labs only.' `
      -RejectMessageEnhancedStatusCode '5.7.1'
  }
}

if ($CatchAll) {
  $catchRule = 'catch-all: unknown patchworklabs.org addresses'
  $mx = @((Invoke-RestMethod "https://dns.google/resolve?name=$Domain&type=MX").Answer.data)
  $otherMx = @($mx | Where-Object { $_ -notmatch 'mail\.protection\.outlook\.com|mx\.microsoft' })
  if (-not ($mx | Where-Object { $_ }) -or $otherMx.Count) {
    Write-Report "MX does not point to Microsoft only, or DNS gave no answer: $($mx -join ', ')"
    if ($Apply) { throw 'Run -CatchAll -Apply only after the MX change.' }
  }
  $known = @(Get-Recipient -ResultSize Unlimited | ForEach-Object { Get-SmtpAddresses $_ } |
      Where-Object { $_ -like "*@$Domain" } | Sort-Object -Unique)

  # An address that is missing here would lose its mail to the catch-all.
  $table = @(
    foreach ($m in $SharedMailboxes) { $m.Name; $m.Aliases }
    foreach ($l in $Lists) { $l.Name }
  ) | Where-Object { $_ } | ForEach-Object { "$_@$Domain" }
  $missing = @($table | Where-Object { $known -notcontains $_ })
  if ($Apply -and ($script:Failures -or $missing.Count)) {
    throw "The catch-all rule is not changed. Failed steps: $script:Failures. Addresses that Exchange does not show yet: $($missing -join ', '). Run the script again in a few minutes."
  }

  # The second pattern is for plus addresses, such as name+shop@.
  $patterns = @($known | ForEach-Object {
      $local, $null = $_ -split '@'
      $tail = '@' + [regex]::Escape($Domain) + '$'
      '^' + [regex]::Escape($local) + $tail
      '^' + [regex]::Escape($local) + '\+\S*' + $tail
    })
  # NotInOrganization: a redirect replaces all recipients. Without it, a staff
  # message to an unknown address and to a client does not reach the client.
  $settings = @{
    FromScope                                      = 'NotInOrganization'
    RecipientDomainIs                              = $Domain
    ExceptIfAnyOfRecipientAddressMatchesPatterns   = $patterns
    RedirectMessageTo                              = "catchall@$Domain"
  }
  Write-Host "Catch-all: $($known.Count) known addresses are left alone."
  foreach ($knownAddress in $known) { Write-Host "         $knownAddress" }
  if ($rules.Name -contains $catchRule) {
    Invoke-Step "refresh rule '$catchRule'" { Set-TransportRule -Identity $catchRule @settings }
  } else {
    Invoke-Step "create rule '$catchRule'" { New-TransportRule -Name $catchRule @settings }
  }
}

Write-Host ''
Write-Host "END    $script:Changes changes $(if ($Apply) { 'attempted' } else { 'planned' }), $script:Failures failed."
if ($script:Failures) { exit 1 }
