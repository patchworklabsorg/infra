# Runs m365/Set-Signatures.ps1 against fake Exchange commands.
#   pwsh -NoProfile -File tests/m365/run.ps1
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$script = Join-Path $PSScriptRoot '../../m365/Set-Signatures.ps1'
$failed = 0
function Check([string]$Name, [bool]$Ok) {
    if ($Ok) { Write-Host "ok    $Name" } else { Write-Host "FAIL  $Name"; $script:failed++ }
}
function Reset {
    $global:Store = @{}; $global:Defaults = @{}; $global:Missing = @(); $global:Ignore = $false
    $global:Live = $true; $global:Postponed = $false
}
function global:Get-Mailbox { [CmdletBinding()]param($Identity) if ($Identity -notin $global:Missing) { $Identity } }
function global:Get-OrganizationConfig { [pscustomobject]@{ PostponeRoamingSignaturesUntilLater = $global:Postponed } }
function global:Invoke-WebRequest { param($Uri, $Method, [switch]$UseBasicParsing) if (-not $global:Live) { throw '404' }; [pscustomobject]@{ StatusCode = 200 } }
# As in Exchange: SignatureHtmlBody goes to the named signature. SignatureHtml
# always goes to the one old mailbox signature, also when there is a name.
function global:Set-MailboxMessageConfiguration {
    param($Identity, $SignatureName, $SignatureHtml, $SignatureHtmlBody, $DefaultSignature, $DefaultSignatureOnReply, $AutoAddSignature, $AutoAddSignatureOnReply)
    if ($DefaultSignature) { $global:Defaults[$Identity] = "$DefaultSignature|$DefaultSignatureOnReply" }
    if ($SignatureHtml) { $global:Store[$Identity] = $SignatureHtml }
    if ($SignatureHtmlBody -and -not $global:Ignore) { $global:Store["$Identity|$SignatureName"] = $SignatureHtmlBody }
}
function global:Get-MailboxMessageConfiguration {
    param($Identity, $SignatureName)
    [pscustomobject]@{
        SignatureHtml     = $global:Store[$Identity]
        SignatureHtmlBody = $global:Store["$Identity|$SignatureName"]
        SignaturesList    = @($global:Store.Keys | Where-Object { $_ -like "$Identity|*" })
    }
}
function Fails([scriptblock]$Run) { try { & $Run *> $null; $false } catch { $true } }

$at = '@patchworklabs.org'
Reset; & $script *> $null
$staff = @((Get-Content -Raw (Join-Path $PSScriptRoot '../../ad/org.json') | ConvertFrom-Json).users |
        Where-Object { $_.kind -eq 'person' -and $_.PSObject.Properties['aliases'] })
Check 'every person with a mailbox gets four signatures' ($Store.Count -eq 4 * $staff.Count)
$h = $Store["mayonej$at|Patchwork: Seam"]
Check 'shows the first alias' ($h -like '*mailto:jasper@patchworklabs.org*')
Check 'escapes the title' ($h -like '*Founder &amp; Director of Programs*')
Check 'shows pronouns' ($h -like '*>he/they</span>*')
Check 'no placeholder is left' (-not ($Store.Values | Where-Object { $_ -like '*{{*' }))
Check 'does not touch the defaults' ($Defaults.Count -eq 0)

Reset; & $script -WhatIf *> $null
Check 'WhatIf changes nothing' ($Store.Count -eq 0)
Reset; & $script -Identity sidwaa -MakeDefault *> $null
Check 'Identity limits the run' ($Store.Count -eq 4)
Check 'MakeDefault sets both defaults' ($Defaults["sidwaa$at"] -eq 'Patchwork: Running stitch|Patchwork: Reply thread')
Reset; $global:Missing = @("sidwaa$at"); & $script *> $null
Check 'skips a person with no mailbox' ($Store.Count -eq 4 * ($staff.Count - 1))
Reset; $global:Live = $false; & $script -Identity sidwaa *> $null
Check 'skips Running stitch while the GIF is not live' ($Store.Count -eq 3)
Reset; $global:Ignore = $true
Check 'fails when Exchange does not keep the signatures' (Fails { & $script })
Check 'and keeps the old mailbox signature' ($Store.Count -eq 0)
Reset; Check 'Single needs roaming signatures off' (Fails { & $script -Single seam })
Check 'and changes nothing' ($Store.Count -eq 0)
Reset; $global:Postponed = $true; & $script -Single seam *> $null
Check 'Single sets one signature for each person' ($Store.Count -eq $staff.Count)
Check 'refuses an unknown person' (Fails { & $script -Identity nobody })
if ($failed) { Write-Host "$failed failed"; exit 1 }
