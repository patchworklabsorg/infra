# Runs m365/Set-Signatures.ps1 against fake Exchange commands.
#   pwsh -NoProfile -File tests/m365/run.ps1
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$script = Join-Path $PSScriptRoot '../../m365/Set-Signatures.ps1'
$failed = 0
function Check([string]$Name, [bool]$Ok) {
    if ($Ok) { Write-Host "ok    $Name" } else { Write-Host "FAIL  $Name"; $script:failed++ }
}
function Reset { $global:Store = @{}; $global:Auto = @(); $global:Missing = @(); $global:Postponed = $true }
function global:Get-Mailbox { [CmdletBinding()]param($Identity) if ($Identity -notin $global:Missing) { $Identity } }
function global:Get-OrganizationConfig { [pscustomobject]@{ PostponeRoamingSignaturesUntilLater = $global:Postponed } }
function global:Set-MailboxMessageConfiguration {
    param($Identity, $SignatureHtml, $AutoAddSignature, $AutoAddSignatureOnReply)
    $global:Store[$Identity] = $SignatureHtml
    if ($AutoAddSignature -and $AutoAddSignatureOnReply) { $global:Auto += $Identity }
}
function Fails([scriptblock]$Run) { try { & $Run *> $null; $false } catch { $true } }

$at = '@patchworklabs.org'
$staff = @((Get-Content -Raw (Join-Path $PSScriptRoot '../../ad/org.json') | ConvertFrom-Json).users |
        Where-Object { $_.kind -eq 'person' -and $_.PSObject.Properties['aliases'] })
foreach ($d in 'running-stitch', 'seam', 'quilt-block', 'reply-thread') {
    Reset; & $script -Design $d *> $null
    Check "$d goes to every person with a mailbox" ($Store.Count -eq $staff.Count)
    Check "$d has no placeholder left" (-not ($Store.Values | Where-Object { $_ -like '*{{*' }))
}
Reset; & $script -Design seam *> $null
$h = $Store["mayonej$at"]
Check 'shows the first alias' ($h -like '*mailto:jasper@patchworklabs.org*')
Check 'escapes the title' ($h -like '*Founder &amp; Director of Programs*')
Check 'shows pronouns' ($h -like '*>he/they</span>*')
Check 'does not add it to mail automatically' ($Auto.Count -eq 0)

Reset; & $script -Design seam -WhatIf *> $null
Check 'WhatIf changes nothing' ($Store.Count -eq 0)
Reset; & $script -Design seam -Identity sidwaa -MakeDefault *> $null
Check 'Identity limits the run' ($Store.Count -eq 1)
Check 'MakeDefault adds it to new mail and replies' ($Auto -contains "sidwaa$at")
Reset; $global:Missing = @("sidwaa$at"); & $script -Design seam *> $null
Check 'skips a person with no mailbox' ($Store.Count -eq $staff.Count - 1)
Reset; $global:Postponed = $false
Check 'fails while roaming signatures are on' (Fails { & $script -Design seam })
Check 'and changes nothing' ($Store.Count -eq 0)
Reset; Check 'refuses an unknown person' (Fails { & $script -Design seam -Identity nobody })
if ($failed) { Write-Host "$failed failed"; exit 1 }
