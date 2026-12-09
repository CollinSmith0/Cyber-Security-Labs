<#
.SYNOPSIS
    Permanently deletes everything the lab created, so you can rebuild from scratch.

.DESCRIPTION
    Deletes ONLY objects that carry the lab's markers:
      - users whose companyName is the lab company (config\lab.config.psd1)
      - vendor guests whose email is on the lab's .example vendor domain
      - accounts whose employeeId belongs to a lab new hire (data\hr_changes.csv)
      - groups whose description starts with the lab tag, e.g. [CVHLAB]
    Your own admin accounts (labadmin, your personal account) are never touched.

    Objects are deleted AND purged from the recycle bin so the same names can be reused.
    This cannot be undone. You are asked to confirm; use -WhatIf to preview.

.EXAMPLE
    .\lab\99-Remove-Lab.ps1 -WhatIf
.EXAMPLE
    .\lab\99-Remove-Lab.ps1
#>
[CmdletBinding(SupportsShouldProcess, ConfirmImpact = 'High')]
param()
$ErrorActionPreference = 'Stop'
Import-Module (Join-Path $PSScriptRoot 'LabTools.psm1') -Force

$cfg = Get-LabConfig
Connect-Lab
$me = (Get-MgContext).Account

$users = @{}
foreach ($u in @(Get-LabLabUsers) + @(Get-LabVendorGuests)) { $users[$u.id] = $u }
$changesPath = Join-Path (Get-LabPath Data) 'hr_changes.csv'
if (Test-Path $changesPath) {
    foreach ($c in Import-Csv $changesPath) {
        foreach ($u in @(Find-LabUserByEmployeeId -EmployeeId $c.EmployeeId)) { $users[$u.id] = $u }
    }
}
$users = @($users.Values | Where-Object { $_.userPrincipalName -ne $me })
$groups = @((Get-LabGroupMap -Refresh).Values | Where-Object { $_.description -like "[$($cfg.LabTag)]*" })

Write-Host ''
Write-Host "Found $($users.Count) lab users and $($groups.Count) lab groups in $(Get-LabTenantDomain)." -ForegroundColor Yellow
if (-not $users.Count -and -not $groups.Count) { Write-Host 'Nothing to remove.'; return }

if ($PSCmdlet.ShouldProcess("$($users.Count) users and $($groups.Count) groups", 'Permanently delete (cannot be undone)')) {
    $i = 0
    foreach ($u in $users) {
        $i++; Write-Progress -Activity 'Deleting users' -Status $u.userPrincipalName -PercentComplete (100 * $i / $users.Count)
        Remove-LabUserPermanently -UserId $u.id
    }
    $i = 0
    foreach ($g in $groups) {
        $i++; Write-Progress -Activity 'Deleting groups' -Status $g.displayName -PercentComplete (100 * $i / [math]::Max(1, $groups.Count))
        try { Invoke-LabGraph -Method DELETE -Uri ('v1.0/groups/{0}' -f $g.id) | Out-Null } catch { if (-not (Test-LabNotFound $_)) { throw } }
        try { Invoke-LabRetry { Invoke-LabGraph -Method DELETE -Uri ('v1.0/directory/deletedItems/{0}' -f $g.id) | Out-Null } }
        catch { if (-not (Test-LabNotFound $_)) { Write-Warning "Could not purge group $($g.displayName): $($_.Exception.Message)" } }
    }
    Write-Progress -Activity 'Deleting' -Completed
    Write-Host 'Lab removed. Rebuild with: .\lab\01-New-LabData.ps1 -Force; .\lab\02-Initialize-Lab.ps1' -ForegroundColor Green
}
