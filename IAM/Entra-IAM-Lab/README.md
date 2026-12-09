# Entra ID Identity Lifecycle Lab: Cedar Valley Health

A simulated healthcare organization in Microsoft Entra ID (Free tier) where I work as the IAM analyst:
onboarding, transfers, terminations, access requests, access reviews and audits, worked from a ticket queue
and automated with PowerShell and Microsoft Graph.

The tenant is deliberately **messy**. Like a real company, it has missed terminations, leftover access,
separation-of-duties violations and orphaned accounts that have to be found and fixed.

## How the project is split

| Folder | What it is | Who wrote it |
|---|---|---|
| `lab/` | Lab equipment: builds the fake company, plants the problems, checks progress, resets | Lab setup |
| `scripts/` | **My IAM tooling**: the PowerShell I use to work the tickets | Me |
| `queue/` | The ticket queue, one Markdown file per ticket with my work notes | Generated, then worked by me |
| `evidence/` | Before/after exports and reports attached to tickets (sanitized) | Me |
| `config/` | Org chart and the RBAC role matrix (who gets what access) | Design |
| `data/` | The fictional HR system (source of truth) | Generated |
| `docs/` | Answer key and notes | Design |

## The organization

**Cedar Valley Health**: a regional outpatient clinic network, about 64 staff across 3 sites (Main Campus,
Northside Clinic, Riverbend Clinic) and 11 departments, from Medical Staff and Nursing to Revenue Cycle, Compliance and IT.
Worker types: employees, agency travel nurses (contractors), medical students, and EHR vendor guests.

Access is role-based (`config/role-matrix.psd1`):
- **Automatic:** worker type + location + department + job title groups, driven by HR data
- **Requestable:** restricted records, break-glass, EHR admin, BI reports, vendor support (manager + owner approval)
- **Separation of duties:** pharmacy order entry vs. verification, claims entry vs. approval, payroll processing vs. approval, EHR admin vs. access audit
- **Admin accounts:** separate `adm-` accounts for IT staff who hold Entra roles

Security groups stand in for application roles, because there is no real EHR in the lab.

## Setup

Requirements: PowerShell 7, `Install-Module Microsoft.Graph -Scope CurrentUser`, and a Global Administrator
account in a **lab** tenant. Never run this against a real organization's tenant.

```powershell
cd C:\Labs\Cyber-Security-Labs\IAM\Entra-IAM-Lab

.\lab\01-New-LabData.ps1                 # 1. generate HR data + ticket queue (offline)
.\lab\02-Initialize-Lab.ps1 -WhatIf      # 2. dry run: shows what it would create
.\lab\02-Initialize-Lab.ps1              # 3. build the company in Entra (a few minutes)
.\lab\03-Test-LabScenarios.ps1           # 4. everything should show Open
```

Then open `queue/README.md` and start working tickets.

## Practice and reset

| I want to... | Run |
|---|---|
| See what's still open | `.\lab\03-Test-LabScenarios.ps1` (add `-Reveal` to see which accounts) |
| Reset one scenario to re-record it | `.\lab\02-Initialize-Lab.ps1 -Scenario T04` |
| Reset everything (same people) | `.\lab\01-New-LabData.ps1 -Force` then `.\lab\02-Initialize-Lab.ps1` |
| Different people, same problems | Change `RandomSeed` in `config/lab.config.psd1`, run `99-Remove-Lab.ps1`, then the two above |
| Remove the lab completely | `.\lab\99-Remove-Lab.ps1` |

`01-New-LabData.ps1 -Force` overwrites `queue/`. Copy any work notes you want to keep first.

## HR data format (for writing your own scripts)

`data/hr_feed.csv`: one row per person, as HR knows them today:

`EmployeeId, FirstName, LastName, DisplayName, Department, JobTitle, ManagerEmployeeId, Location, EmployeeType, HireDate, EndDate, Status`

`data/hr_changes.csv`: changes HR has entered that IT still has to process. Same columns, plus
`ChangeId, TicketId, ChangeType (Hire | Transfer | NameChange | Termination), EffectiveDate`. Each row holds the
person's record *after* the change.

The link between HR and Entra is the `employeeId` attribute. Admin accounts share their owner's employeeId and
have `employeeType = Admin`.

## Entra ID Free: limits and how this lab handles them

| Premium feature (P1/P2/Governance) | What this lab does instead |
|---|---|
| Lifecycle Workflows | PowerShell joiner/mover/leaver scripts driven by HR data |
| Privileged Identity Management | Separate `adm-` accounts. Temporary roles are granted and removed by ticket |
| Access Reviews | Export, owner decision, removal, documented in the ticket |
| Dynamic groups | Role matrix applied by script |
| Conditional Access | Security defaults (MFA for everyone) |
| 30-day log retention | 7 days on Free, so evidence is exported into the ticket |

In production I'd also use two dedicated cloud-only emergency-access (break-glass) accounts. This lab uses a
personal account as the backup Global Admin.

## Disclaimer

All people, patients and organizations are fictional. Vendor emails use the reserved `.example` domain.
