<#
.SYNOPSIS
    Generates Cedar Valley Health's HR data, the hidden-problem targets and the ticket queue.

.DESCRIPTION
    Runs offline (no tenant needed). Output:
      data\hr_feed.csv      Current HR records - the source of truth (what HR says is true today)
      data\hr_changes.csv   HR changes waiting for IT (hires, transfers, name change, terminations)
      data\scenarios.csv    Lab answer data: which accounts each scenario targets (don't peek while practicing)
      data\generated.json   When and how the data was generated
      queue\*.md            One file per ticket, plus queue\README.md (the queue index)

    The same RandomSeed always produces the same people and scenarios. Dates are relative to -AsOf,
    so re-run this (with -Force) whenever you reset the lab, to keep "starts in 3 days" accurate.

.EXAMPLE
    .\lab\01-New-LabData.ps1
.EXAMPLE
    .\lab\01-New-LabData.ps1 -Force      # regenerate and overwrite the queue (wipes your work notes)
#>
[CmdletBinding()]
param(
    [datetime]$AsOf = (Get-Date).Date,
    [switch]$Force
)
$ErrorActionPreference = 'Stop'
Import-Module (Join-Path $PSScriptRoot 'LabTools.psm1') -Force

$cfg      = Get-LabConfig
$rng      = [System.Random]::new([int]$cfg.RandomSeed)
$dataDir  = Get-LabPath Data
$queueDir = Get-LabPath Queue
New-Item -ItemType Directory -Force -Path $dataDir, $queueDir | Out-Null

if ((Get-ChildItem $queueDir -Filter '*.md' -ErrorAction SilentlyContinue) -and -not $Force) {
    throw "The ticket queue already exists and may contain your work notes. Re-run with -Force to regenerate it."
}

#region Name pools -----------------------------------------------------------------
$FirstNames = @(
    'Aaliyah','Aarav','Abigail','Adebayo','Aiko','Alejandro','Amara','Andre','Anika','Arjun','Beatriz','Benjamin',
    'Camila','Carlos','Chen','Chloe','Daniel','Darius','Deepa','Diego','Elena','Elijah','Emeka','Emily','Fatima',
    'Gabriel','Grace','Hana','Hassan','Ibrahim','Imani','Isabella','Jamal','Jasmine','Javier','José','Julia','Kenji',
    'Keisha','Kofi','Laila','Liam','Lucía','Malik','Maria','Marcus','Maya','Mei','Mohammed','Nadia','Naomi','Nathan',
    'Nia','Noah','Olivia','Omar','Priya','Rafael','Ravi','Rosa','Ryan','Samira','Santiago','Sara','Sofia','Tariq',
    'Thomas','Valentina','Victor','Wei','Xavier','Yara','Yusuf','Zainab','Zoë'
)
$LastNames = @(
    'Abernathy','Adeyemi','Alvarez','Anderson','Bennett','Brooks','Castillo','Chen','Choi','Coleman','Cruz',
    'De La Cruz','Dubois','Edwards','Fernández','Fischer','Garcia','Gupta','Hall','Hernandez','Hughes','Ibrahim',
    'Jackson','Johnson','Kaur','Khan','Kim','Kowalski','Lee','Lopez','Martin','Mendoza','Mitchell','Moreno',
    'Nakamura','Nguyen','Novak','O''Brien','Okafor','Olsen','Patel','Perez','Phillips','Price','Ramirez','Reed',
    'Reyes','Rivera','Robinson','Rossi','Sanchez','Schmidt','Shah','Silva','Singh','Smith-Jones','Sullivan',
    'Tanaka','Thompson','Torres','Tran','Turner','Walker','Washington','Watson','Williams','Wright','Yamamoto',
    'Young','Zhang'
)
#endregion

#region Helpers ----------------------------------------------------------------------
$people       = [ordered]@{}                                   # EmployeeId -> record (everyone, incl. future hires)
$feed         = [System.Collections.Generic.List[object]]::new()
$changes      = [System.Collections.Generic.List[object]]::new()
$scenarios    = [System.Collections.Generic.List[object]]::new()
$tickets      = [System.Collections.Generic.List[object]]::new()
$picked       = [System.Collections.Generic.HashSet[string]]::new()
$usedPrefixes = @{}
$script:nextId = 20001

function Get-RandomItem { param([object[]]$Items) $Items[$rng.Next($Items.Count)] }
function Format-Date    { param([datetime]$Date) $Date.ToString('yyyy-MM-dd') }
function Format-Long    { param([datetime]$Date) $Date.ToString('dddd, MMMM d', [Globalization.CultureInfo]::InvariantCulture) }
function Get-Name       { param($Rec) '{0} {1}' -f $Rec.FirstName, $Rec.LastName }

function New-Person {
    param(
        [string]$Department, [string]$JobTitle, [string]$ManagerId,
        [ValidateSet('Head', 'Manager', 'Staff')][string]$Level = 'Staff',
        [string]$EmployeeType = 'Employee',
        [switch]$NotInFeed
    )
    do {
        $first  = Get-RandomItem $FirstNames
        $last   = Get-RandomItem $LastNames
        $prefix = ConvertTo-LabUpnPrefix -FirstName $first -LastName $last
    } while ($usedPrefixes.ContainsKey($prefix))
    $usedPrefixes[$prefix] = $true

    $id = 'E{0}' -f $script:nextId
    $script:nextId++
    $location = if ($Level -eq 'Head' -or $cfg.AdminDepartments -contains $Department) { $cfg.Locations[0] } else { Get-RandomItem $cfg.Locations }
    $daysAgo  = switch ($Level) { 'Head' { $rng.Next(1500, 4000) } 'Manager' { $rng.Next(700, 3000) } default { $rng.Next(90, 2500) } }

    $rec = [pscustomobject][ordered]@{
        EmployeeId        = $id
        FirstName         = $first
        LastName          = $last
        DisplayName       = "$first $last"
        Department        = $Department
        JobTitle          = $JobTitle
        ManagerEmployeeId = $ManagerId
        Location          = $location
        EmployeeType      = $EmployeeType
        HireDate          = Format-Date $AsOf.AddDays(-$daysAgo)
        EndDate           = ''
        Status            = 'Active'
    }
    $people[$id] = $rec
    if (-not $NotInFeed) { $feed.Add($rec) }
    $rec
}

function Select-Person {
    <# Picks an unused, active employee with this title (each person is used by at most one scenario). #>
    param([Parameter(Mandatory)][string]$Title, [string]$Type = 'Employee')
    $pool = @($feed | Where-Object { $_.JobTitle -eq $Title -and $_.EmployeeType -eq $Type -and $_.Status -eq 'Active' -and -not $picked.Contains($_.EmployeeId) })
    if (-not $pool.Count) { throw "Generator ran out of available '$Title' staff. Increase that headcount in config\lab.config.psd1." }
    $p = $pool[$rng.Next($pool.Count)]
    [void]$picked.Add($p.EmployeeId)
    $p
}

function Get-Active { param([string]$Title) @($feed | Where-Object { $_.JobTitle -eq $Title -and $_.Status -eq 'Active' }) }

function Copy-Record {
    param($Rec)
    $h = [ordered]@{}
    foreach ($p in $Rec.PSObject.Properties) { $h[$p.Name] = $p.Value }
    [pscustomobject]$h
}

function Add-Change {
    param([string]$Type, $Rec, [datetime]$Effective, [string]$TicketId)
    $o = [ordered]@{
        ChangeId      = 'CHG-{0:000}' -f ($changes.Count + 1)
        TicketId      = $TicketId
        ChangeType    = $Type
        EffectiveDate = Format-Date $Effective
    }
    foreach ($p in $Rec.PSObject.Properties) { $o[$p.Name] = $p.Value }
    $changes.Add([pscustomobject]$o)
    $o.ChangeId
}

function Add-Scenario {
    param([string]$Id, [ValidateSet('Hidden', 'Ticket')][string]$Kind, [string]$Title, [string]$EmployeeId = '', [string]$Value = '', [string]$TicketId = '')
    $scenarios.Add([pscustomobject][ordered]@{ ScenarioId = $Id; Kind = $Kind; TicketId = $TicketId; Title = $Title; EmployeeId = $EmployeeId; Value = $Value })
}

function Add-Ticket {
    param(
        [string]$Id, [string]$Scenario, [string]$Type, [string]$Priority, [datetime]$Opened,
        $Requester, [string]$Subject, [string]$EmployeeId, [string[]]$Approvals, [string]$Description
    )
    if ($Requester -is [string]) {
        $requesterText = $Requester
    } else {
        $requesterText = '{0} ({1}, {2})' -f (Get-Name $Requester), $Requester.JobTitle, $Requester.Department
    }
    $tickets.Add([pscustomobject]@{
        TicketId    = $Id
        Scenario    = $Scenario
        Type        = $Type
        Priority    = $Priority
        Opened      = (Format-Date $Opened)
        Requester   = $requesterText
        Subject     = $Subject
        EmployeeId  = $EmployeeId
        Approvals   = $Approvals
        Description = $Description.Trim()
    })
}
#endregion

#region 1. Build the organization ----------------------------------------------------
$heads = @{}
foreach ($unit in $cfg.OrgChart) {
    $bossId = if ($unit.ReportsTo) { $heads[$unit.ReportsTo].EmployeeId } else { '' }
    $head = New-Person -Department $unit.Department -JobTitle $unit.Head -ManagerId $bossId -Level Head
    $heads[$unit.Head] = $head

    $managers = @()
    foreach ($t in ($unit.Managers.Keys | Sort-Object)) {
        for ($i = 0; $i -lt $unit.Managers[$t]; $i++) {
            $managers += New-Person -Department $unit.Department -JobTitle $t -ManagerId $head.EmployeeId -Level Manager
        }
    }
    foreach ($t in ($unit.Staff.Keys | Sort-Object)) {
        for ($i = 0; $i -lt $unit.Staff[$t]; $i++) {
            $boss = if ($managers.Count) { Get-RandomItem $managers } else { $head }
            [void](New-Person -Department $unit.Department -JobTitle $t -ManagerId $boss.EmployeeId)
        }
    }
}
$ceo = $heads['Chief Executive Officer']; $cmo = $heads['Chief Medical Officer']; $don = $heads['Director of Nursing']
$cpo = $heads['Compliance & Privacy Officer']; $hrd = $heads['HR Director']; $itd = $heads['IT Director']
$pam = $heads['Patient Access Manager']; $rxm = $heads['Pharmacy Manager']
$hrg = (Get-Active 'HR Generalist')[0]; $billSup = (Get-Active 'Billing Supervisor')[0]; $ehrAnalyst = (Get-Active 'EHR Analyst')[0]
$chargeNurses = Get-Active 'Charge Nurse'
#endregion

#region 2. Worker types and former staff ---------------------------------------------
# Travel nurses (agency contractors): one current, one whose contract already ended (P02).
$travelActive = Select-Person 'Registered Nurse'
$travelActive.EmployeeType = 'Contractor'; $travelActive.HireDate = Format-Date $AsOf.AddDays(-46); $travelActive.EndDate = Format-Date $AsOf.AddDays(45)
$travelExpired = Select-Person 'Registered Nurse'
$travelExpired.EmployeeType = 'Contractor'; $travelExpired.HireDate = Format-Date $AsOf.AddDays(-99); $travelExpired.EndDate = Format-Date $AsOf.AddDays(-8)

# Medical student whose rotation ended (P03).
$student = New-Person -Department 'Medical Staff' -JobTitle 'Medical Student' -ManagerId (Get-RandomItem (Get-Active 'Physician')).EmployeeId -EmployeeType Student
$student.HireDate = Format-Date $AsOf.AddDays(-38); $student.EndDate = Format-Date $AsOf.AddDays(-10)
[void]$picked.Add($student.EmployeeId)

# Former staff. P01: missed termination. P08: offboarded, but their admin account was forgotten.
$p01 = Select-Person 'Registered Nurse'
$p01.Status = 'Terminated'; $p01.EndDate = Format-Date $AsOf.AddDays(-21)
$formerSysadmin = New-Person -Department 'IT' -JobTitle 'Systems Administrator' -ManagerId $itd.EmployeeId
$formerSysadmin.Status = 'Terminated'; $formerSysadmin.EndDate = Format-Date $AsOf.AddDays(-30)
[void]$picked.Add($formerSysadmin.EmployeeId)
# Properly offboarded former staff (realistic noise - nothing to fix).
foreach ($old in @(
        @{ D = 'Patient Access'; T = 'Front Desk Representative'; M = $pam.EmployeeId; Days = 120 }
        @{ D = 'Revenue Cycle';  T = 'Medical Coder';             M = $billSup.EmployeeId; Days = 200 })) {
    $f = New-Person -Department $old.D -JobTitle $old.T -ManagerId $old.M
    $f.Status = 'Terminated'; $f.EndDate = Format-Date $AsOf.AddDays(-$old.Days)
    [void]$picked.Add($f.EmployeeId)
}
#endregion

#region 3. Hidden problems (P01-P13) --------------------------------------------------
Add-Scenario P01 Hidden 'Terminated nurse still enabled with EHR access' $p01.EmployeeId 'EnableWithAccess'
Add-Scenario P02 Hidden 'Travel nurse contract ended, account still active' $travelExpired.EmployeeId
Add-Scenario P03 Hidden 'Medical student rotation ended, account still active' $student.EmployeeId
$x = Select-Person 'Front Desk Representative'
Add-Scenario P04 Hidden 'Transfer leftovers: front desk rep still has billing access' $x.EmployeeId 'AddGroups:SG-APP-EHR-Billing;SG-ROLE-BILL-ClaimsEntry'
$x = Select-Person 'Pharmacy Technician'
Add-Scenario P05 Hidden 'SoD: pharmacy tech can also verify orders' $x.EmployeeId 'AddGroups:SG-ROLE-RX-Verify'
$x = Select-Person 'Medical Coder'
Add-Scenario P06 Hidden 'SoD: medical coder can also approve claims' $x.EmployeeId 'AddGroups:SG-ROLE-BILL-ClaimsApprove'
$x = Select-Person 'Service Desk Analyst'
Add-Scenario P07 Hidden 'Admin role on an everyday (non-adm) account' $x.EmployeeId 'AssignRole:Helpdesk Administrator'
Add-Scenario P08 Hidden 'Admin account still enabled for a former sysadmin' $formerSysadmin.EmployeeId 'AdminAccount:Cloud Application Administrator'
Add-Scenario P09 Hidden 'Shared nursing station login' '' 'SharedAccount:nursing.station.north|Nursing Station North|Nursing|Northside Clinic|SG-APP-EHR-Nursing;SG-PHI-ClinicalNotes;SG-LOC-Northside'
Add-Scenario P10 Hidden 'Orphaned service account with no owner' '' 'ServiceAccount:svc-faxserver|Fax Server Service|Health Information Management|Main Campus|SG-DEPT-HIM'
Add-Scenario P12 Hidden 'Stale EHR vendor guest with admin access' '' ('VendorGuest:support.engineer@{0}|CareChart Support Engineer|SG-APP-EHR-Admin' -f $cfg.VendorDomain)
$x = Select-Person 'Phlebotomist'
Add-Scenario P13 Hidden 'Job title in Entra does not match HR' $x.EmployeeId 'StaleTitle:Medical Assistant'
#endregion

#region 4. Tickets (T01-T18) -----------------------------------------------------------
# T01 - new RN, starts in 3 days
$cn = Get-RandomItem $chargeNurses
$t = New-Person -Department 'Nursing' -JobTitle 'Registered Nurse' -ManagerId $cn.EmployeeId -NotInFeed
$t.HireDate = Format-Date $AsOf.AddDays(3)
$chg = Add-Change Hire $t $AsOf 'REQ-1001'
Add-Scenario T01 Ticket 'New RN, starts in 3 days' $t.EmployeeId '' 'REQ-1001'
Add-Ticket REQ-1001 T01 'Request - Onboarding' 'Normal' $AsOf $cn "New hire: $(Get-Name $t) - Registered Nurse" $t.EmployeeId `
    @("HR: Approved - hire entered in HR ($chg)", "Hiring manager: Approved - $(Get-Name $cn)") @"
Hi team,

We have a new RN joining us: $(Get-Name $t) (Employee ID $($t.EmployeeId)). First day is $(Format-Long ([datetime]$t.HireDate)) at $($t.Location), reporting to me.
Please have their account and the usual nursing access ready for day one. Their HR record is already in.

Thanks!
"@

# T02 - travel nurse, 13-week contract
$cn2 = Get-RandomItem $chargeNurses
$t = New-Person -Department 'Nursing' -JobTitle 'Registered Nurse' -ManagerId $cn2.EmployeeId -EmployeeType Contractor -NotInFeed
$t.HireDate = Format-Date $AsOf.AddDays(1); $t.EndDate = Format-Date $AsOf.AddDays(92)
$chg = Add-Change Hire $t $AsOf 'REQ-1002'
Add-Scenario T02 Ticket 'Travel nurse, 13-week contract' $t.EmployeeId '' 'REQ-1002'
Add-Ticket REQ-1002 T02 'Request - Onboarding' 'High' $AsOf $don "Travel nurse starting tomorrow: $(Get-Name $t)" $t.EmployeeId `
    @("HR: Approved - contractor entered in HR ($chg)", "Department head: Approved - $(Get-Name $don)") @"
Hello,

MedStaff Travel Partners is placing a travel RN with us: $(Get-Name $t) (ID $($t.EmployeeId)).
Contract runs $(Format-Date ([datetime]$t.HireDate)) through $($t.EndDate) (13 weeks) at $($t.Location), reporting to $(Get-Name $cn2).
They'll need the same EHR access as our staff nurses for the length of the contract.
"@

# T03 - new physician
$t = New-Person -Department 'Medical Staff' -JobTitle 'Physician' -ManagerId $cmo.EmployeeId -NotInFeed
$t.HireDate = Format-Date $AsOf.AddDays(7)
$chg = Add-Change Hire $t $AsOf 'REQ-1003'
Add-Scenario T03 Ticket 'New physician' $t.EmployeeId '' 'REQ-1003'
Add-Ticket REQ-1003 T03 'Request - Onboarding' 'Normal' $AsOf $cmo "Provider onboarding: Dr. $(Get-Name $t)" $t.EmployeeId `
    @("HR: Approved - hire entered in HR ($chg)", "Credentialing: Approved - privileges granted", "CMO: Approved - $(Get-Name $cmo)") @"
Dr. $(Get-Name $t) (ID $($t.EmployeeId)) has completed credentialing and starts $(Format-Long ([datetime]$t.HireDate)) at $($t.Location).
Standard provider access please.
"@

# T04 - medical assistant moves to the front desk
$p = Select-Person 'Medical Assistant'
$oldMgr = $people[$p.ManagerEmployeeId]
$n = Copy-Record $p; $n.Department = 'Patient Access'; $n.JobTitle = 'Front Desk Representative'; $n.ManagerEmployeeId = $pam.EmployeeId
$chg = Add-Change Transfer $n $AsOf 'REQ-1004'
Add-Scenario T04 Ticket 'Medical assistant moves to front desk' $p.EmployeeId '' 'REQ-1004'
Add-Ticket REQ-1004 T04 'Request - Transfer' 'Normal' $AsOf $pam "Transfer: $(Get-Name $p) from Nursing to Patient Access" $p.EmployeeId `
    @("HR: Approved - transfer entered in HR ($chg)", "Current manager: Approved - $(Get-Name $oldMgr)", "New manager: Approved - $(Get-Name $pam)") @"
$(Get-Name $p) is moving from Medical Assistant (Nursing) to Front Desk Representative on my team, effective today.
Please set them up for front desk work. They start at the desk this afternoon.
"@

# T05 - RN promoted to charge nurse
$p = Select-Person 'Registered Nurse'
$n = Copy-Record $p; $n.JobTitle = 'Charge Nurse'; $n.ManagerEmployeeId = $don.EmployeeId
$chg = Add-Change Transfer $n $AsOf 'REQ-1005'
Add-Scenario T05 Ticket 'RN promoted to charge nurse' $p.EmployeeId '' 'REQ-1005'
Add-Ticket REQ-1005 T05 'Request - Role change' 'Normal' $AsOf $don "Promotion: $(Get-Name $p) to Charge Nurse" $p.EmployeeId `
    @("HR: Approved - promotion entered in HR ($chg)", "Department head: Approved - $(Get-Name $don)") @"
Happy to share that $(Get-Name $p) has been promoted to Charge Nurse, effective today, now reporting to me.
They'll need to approve staff schedules going forward.
"@

# T06 - legal name change
$p = Select-Person 'Scheduler'
do { $newLast = Get-RandomItem $LastNames } while ($newLast -eq $p.LastName)
$n = Copy-Record $p; $n.LastName = $newLast; $n.DisplayName = "$($p.FirstName) $newLast"
$chg = Add-Change NameChange $n $AsOf 'REQ-1006'
Add-Scenario T06 Ticket 'Legal name change' $p.EmployeeId $newLast 'REQ-1006'
Add-Ticket REQ-1006 T06 'Request - Account change' 'Low' $AsOf $hrg "Legal name change: $(Get-Name $p) -> $($p.FirstName) $newLast" $p.EmployeeId `
    @("HR: Approved - name change verified and entered in HR ($chg)") @"
$(Get-Name $p) (ID $($p.EmployeeId)) has legally changed their last name to $newLast. HR has verified documentation and updated the record.
Please update their name everywhere, including how they sign in. They asked that nothing break for their scheduling work.
"@

# T07 - scheduled termination
$p = Select-Person 'Phlebotomist'
$n = Copy-Record $p; $n.Status = 'Terminated'; $n.EndDate = Format-Date $AsOf
$chg = Add-Change Termination $n $AsOf 'REQ-1007'
Add-Scenario T07 Ticket 'Scheduled termination, end of day' $p.EmployeeId '' 'REQ-1007'
Add-Ticket REQ-1007 T07 'Request - Offboarding' 'Normal' $AsOf $hrg "Offboarding: $(Get-Name $p) - last day today" $p.EmployeeId `
    @("HR: Approved - termination entered in HR ($chg)") @"
$(Get-Name $p) (Phlebotomist, Laboratory) resigned; today is their last day. Please remove access at end of shift (5:00 PM).
Voluntary resignation, eligible for rehire. Badge and equipment are being collected by their manager.
"@

# T08 - urgent termination of a sysadmin (has an admin account)
$p = Select-Person 'Systems Administrator'
$n = Copy-Record $p; $n.Status = 'Terminated'; $n.EndDate = Format-Date $AsOf
$chg = Add-Change Termination $n $AsOf 'REQ-1008'
Add-Scenario T08 Ticket 'URGENT termination of a sysadmin' $p.EmployeeId '' 'REQ-1008'
Add-Ticket REQ-1008 T08 'Request - Offboarding' 'Urgent' $AsOf $hrd "CONFIDENTIAL - immediate termination: $(Get-Name $p)" $p.EmployeeId `
    @("HR: Approved - termination entered in HR ($chg)", "Legal: Approved", "IT Director: Informed - $(Get-Name $itd)") @"
CONFIDENTIAL. $(Get-Name $p) (Systems Administrator, IT) is being terminated effective immediately.
The meeting is at 2:00 PM today. All access, including any administrative access, must be removed during the meeting.
Do not discuss this with the IT team before 2:00 PM.
"@

# T09 - pharmacy tech wants verification rights
$p = Select-Person 'Pharmacy Technician'
Add-Scenario T09 Ticket 'Pharmacy tech asks for verification rights' $p.EmployeeId 'Requested:SG-ROLE-RX-Verify' 'REQ-1009'
Add-Ticket REQ-1009 T09 'Request - Access' 'Normal' $AsOf $p 'Need pharmacist verification access for weekends' $p.EmployeeId `
    @("Manager: Approved - $(Get-Name $rxm)", 'Group owner: not requested') @"
Hi IT, we're short on pharmacists on weekends and orders back up. Can I get verification rights (SG-ROLE-RX-Verify)
so I can verify orders when no pharmacist is around? $(Get-Name $rxm) said it's OK.
"@

# T10 - billing wants clinical notes
$p = Select-Person 'Billing Specialist'
Add-Scenario T10 Ticket 'Billing asks for clinical notes' $p.EmployeeId 'Requested:SG-PHI-ClinicalNotes' 'REQ-1010'
Add-Ticket REQ-1010 T10 'Request - Access' 'Normal' $AsOf $p 'Access to clinical notes for claim denials' $p.EmployeeId `
    @("Manager: Approved - $(Get-Name $billSup)", 'Data owner: not requested') @"
Hi IT, I keep getting denied claims for diagnosis mismatches. Can I get access to the clinical notes in the EHR so I can
check what the doctor actually wrote? My supervisor said OK. Thanks!
"@

# T11 - BI reports, no manager approval
$p = Select-Person 'Scheduler'
Add-Scenario T11 Ticket 'BI reports request with no manager approval' $p.EmployeeId 'Requested:SG-APP-BI-Reports' 'REQ-1011'
Add-Ticket REQ-1011 T11 'Request - Access' 'Low' $AsOf $p 'Access to BI reports' $p.EmployeeId `
    @('Manager: MISSING', 'Group owner: MISSING') @"
Can I get access to the BI reports? I want to look at no-show trends for my clinic. Thanks.
"@

# T12 - restricted records for a physician, fully approved
$p = Select-Person 'Physician'
Add-Scenario T12 Ticket 'Restricted records for a physician (approved)' $p.EmployeeId 'Requested:SG-PHI-RestrictedRecords' 'REQ-1012'
Add-Ticket REQ-1012 T12 'Request - Access' 'Normal' $AsOf $p 'Access to restricted (behavioral health) records' $p.EmployeeId `
    @("Manager: Approved - $(Get-Name $cmo)", "Group owner: Approved - $(Get-Name $cpo) (Compliance & Privacy Officer)") @"
I'm taking over a behavioral-health panel starting next week and need access to restricted records (SG-PHI-RestrictedRecords).
Both approvals are attached.
"@

# T13 - temporary admin role
$p = Select-Person 'Systems Administrator'
Add-Scenario T13 Ticket 'Temporary Groups Administrator for 4 hours' $p.EmployeeId 'TempRole:Groups Administrator' 'REQ-1013'
Add-Ticket REQ-1013 T13 'Request - Privileged access' 'Normal' $AsOf $p 'Temporary Groups Administrator (4 hours)' $p.EmployeeId `
    @("Change CR-2291: Approved - $(Get-Name $itd) (IT Director)") @"
I need Groups Administrator on my admin account for 4 hours tonight (6:00-10:00 PM) to clean up stale groups after the EHR
upgrade (CR-2291). Please remove it afterward.
"@

# T14 - vendor guest, 2 weeks
$vFirst = Get-RandomItem $FirstNames; $vLast = Get-RandomItem $LastNames
$vEmail = '{0}@{1}' -f (ConvertTo-LabUpnPrefix -FirstName $vFirst -LastName $vLast), $cfg.VendorDomain
$vEnd = Format-Date $AsOf.AddDays(14)
Add-Scenario T14 Ticket 'EHR vendor engineer, 2-week guest access' '' "Guest:$vEmail|$vFirst $vLast|SG-EXT-EHR-Vendor-Support|$vEnd" 'REQ-1014'
Add-Ticket REQ-1014 T14 'Request - External access' 'Normal' $AsOf $ehrAnalyst "Guest access for CareChart engineer $vFirst $vLast" '' `
    @("Sponsor: Approved - $(Get-Name $ehrAnalyst) (EHR Analyst)", "Group owner: Approved - $(Get-Name $itd) (IT Director)") @"
CareChart (our EHR vendor) is sending $vFirst $vLast ($vEmail) to help with the interface upgrade.
They need vendor support access (SG-EXT-EHR-Vendor-Support) from today through $vEnd. I'm the sponsor.
"@

# T15 - suspected compromise
$p = Select-Person 'Registered Nurse'
Add-Scenario T15 Ticket 'Suspicious MFA prompts' $p.EmployeeId '' 'INC-2001'
Add-Ticket INC-2001 T15 'Incident - Security' 'High' $AsOf $p "Weird sign-in approvals on my phone" $p.EmployeeId @('n/a (incident)') @"
I got like 10 'approve sign-in' pop-ups on my phone around 3 AM and I think I hit approve on one by accident.
I wasn't trying to log in. Is my account OK??
"@

# T16 - break-the-glass review
$p = Select-Person 'Physician'
Add-Scenario T16 Ticket 'Break-the-glass access review' $p.EmployeeId 'AddGroups:SG-EHR-BreakGlass' 'INC-2002'
Add-Ticket INC-2002 T16 'Incident - Privacy review' 'High' $AsOf $cpo "Break-the-glass alert: Dr. $(Get-Name $p)" $p.EmployeeId @('n/a (privacy review)') @"
The EHR flagged a break-the-glass event: Dr. $(Get-Name $p) used emergency access at 02:14 on $(Format-Date $AsOf.AddDays(-1))
to open a restricted behavioral-health record (ED transfer). Emergency access should have ended with the shift.
Please confirm what access they currently hold, remove the emergency access, and attach evidence for my review.
"@

# T17 - quarterly access review of clinical notes
$ea = Select-Person 'Executive Assistant'; $rc = Select-Person 'Referral Coordinator'
Add-Scenario T17 Ticket 'Quarterly access review: SG-PHI-ClinicalNotes' "$($ea.EmployeeId);$($rc.EmployeeId)" 'AddGroups:SG-PHI-ClinicalNotes' 'TASK-3001'
Add-Ticket TASK-3001 T17 'Task - Access review' 'Normal' $AsOf $cmo 'Quarterly access review: SG-PHI-ClinicalNotes' '' @('n/a (scheduled task)') @"
The quarterly access review for SG-PHI-ClinicalNotes is due by $(Format-Date $AsOf.AddDays(14)). As the group owner, please send me
the current member list with each person's department and title. I'll mark keep/remove; please remove anyone I reject and
attach the completed review as evidence.
"@

# T18 - monthly reconciliation
Add-Scenario T18 Ticket 'Monthly HR-to-identity reconciliation' '' '' 'TASK-3002'
Add-Ticket TASK-3002 T18 'Task - Audit' 'Normal' $AsOf $cpo 'Monthly HR-to-identity reconciliation' '' @('n/a (scheduled task)') @"
Monthly reconciliation is due. Compare the HR system (data\hr_feed.csv) with Entra ID and report and fix any discrepancies:
terminations, expired contracts, access that doesn't match the person's role, privileged access, accounts with no owner,
shared accounts and external guests. Please attach your findings report.
"@

# P11 is created last on purpose: it adds one person without changing anyone generated above.
# The restricted-records group's only owner is a privacy analyst who left 2.5 months ago.
$formerOwner = New-Person -Department 'Compliance & Privacy' -JobTitle 'Privacy Analyst' -ManagerId $cpo.EmployeeId
$formerOwner.Status = 'Terminated'; $formerOwner.EndDate = Format-Date $AsOf.AddDays(-75)
Add-Scenario P11 Hidden 'Patient-data group owned only by someone who left' $formerOwner.EmployeeId 'StaleOwner:SG-PHI-RestrictedRecords'
#endregion

#region 5. Write everything -----------------------------------------------------------
$feed    | Sort-Object EmployeeId | Export-Csv (Join-Path $dataDir 'hr_feed.csv') -Encoding utf8
$changes | Export-Csv (Join-Path $dataDir 'hr_changes.csv') -Encoding utf8
$scenarios | Export-Csv (Join-Path $dataDir 'scenarios.csv') -Encoding utf8
[ordered]@{
    GeneratedOn = (Get-Date).ToString('o')
    AsOf        = Format-Date $AsOf
    RandomSeed  = $cfg.RandomSeed
    Company     = $cfg.CompanyName
    HRRecords   = $feed.Count
    Changes     = $changes.Count
    Tickets     = $tickets.Count
} | ConvertTo-Json | Set-Content (Join-Path $dataDir 'generated.json') -Encoding utf8

Get-ChildItem $queueDir -Filter '*.md' -ErrorAction SilentlyContinue | Remove-Item
foreach ($t in $tickets) {
    $approvalLines = ($t.Approvals | ForEach-Object { "- $_" }) -join "`n"
    $emp = if ($t.EmployeeId) { $t.EmployeeId } else { '-' }
    @"
# $($t.TicketId) - $($t.Subject)

| Field | Value |
|---|---|
| Ticket | $($t.TicketId) |
| Type | $($t.Type) |
| Priority | $($t.Priority) |
| Status | New |
| Opened | $($t.Opened) |
| Requester | $($t.Requester) |
| Employee ID | $emp |

**Approvals**
$approvalLines

## Description

$($t.Description)

## Work notes

_What you checked, what you changed, and where the evidence is._

## Resolution

_Resolved / Denied / Returned to requester - and why._
"@ | Set-Content (Join-Path $queueDir "$($t.TicketId).md") -Encoding utf8
}

$rows = ($tickets | ForEach-Object { '| [{0}]({0}.md) | {1} | {2} | {3} | New |' -f $_.TicketId, $_.Type, $_.Priority, $_.Subject }) -join "`n"
@"
# Cedar Valley Health - IAM ticket queue

Opened $(Format-Date $AsOf). Update the Status column (New / In progress / Resolved / Denied / Returned) as you work.

| Ticket | Type | Priority | Subject | Status |
|---|---|---|---|---|
$rows
"@ | Set-Content (Join-Path $queueDir 'README.md') -Encoding utf8
#endregion

Write-Host ''
Write-Host "Cedar Valley Health data generated (as of $(Format-Date $AsOf), seed $($cfg.RandomSeed))" -ForegroundColor Green
Write-Host ("  HR records : {0}  ({1} active, {2} terminated)" -f $feed.Count, @($feed | Where-Object Status -eq 'Active').Count, @($feed | Where-Object Status -eq 'Terminated').Count)
Write-Host ("  HR changes : {0}" -f $changes.Count)
Write-Host ("  Tickets    : {0}  -> queue\README.md" -f $tickets.Count)
Write-Host ''
Write-Host 'Next: review data\hr_feed.csv, then run lab\02-Initialize-Lab.ps1 -WhatIf' -ForegroundColor Cyan
