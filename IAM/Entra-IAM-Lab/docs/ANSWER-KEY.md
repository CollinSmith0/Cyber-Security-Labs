# Answer key - expected outcomes

> **Spoilers.** Work the ticket first, then compare. The exact people involved are in `data/scenarios.csv`,
> and `.\lab\03-Test-LabScenarios.ps1 -Reveal` shows them.

These are the outcomes a strong IAM analyst would reach. Your *reasoning*, as written in the ticket's work notes
and said in the voice-over, matters as much as the end state.

## Hidden problems (found during T18, the monthly reconciliation)

| ID | Expected outcome | What to say on camera |
|---|---|---|
| P01 | Disable, revoke sessions, remove all groups. Note that it was a **missed termination** found 3 weeks late | An ex-employee with clinical-notes access is a reportable privacy risk. Check with Compliance whether the account was used after the end date |
| P02 | Disable and remove access. Note that the contractor end date wasn't enforced | Contractor end dates need automation, not memory |
| P03 | Same as P02, for a student | Students and residents rotate constantly, so end dates are the control |
| P04 | Remove `SG-APP-EHR-Billing` and `SG-ROLE-BILL-ClaimsEntry`, confirm with the manager | Movers keep old access unless someone removes it: "privilege creep" |
| P05 | Remove `SG-ROLE-RX-Verify` | One person entering *and* verifying a medication order defeats the safety check |
| P06 | Remove `SG-ROLE-BILL-ClaimsApprove` | Same SoD logic, but with fraud risk |
| P07 | Remove the role from the everyday account. If the person truly needs it, use an `adm-` account | Admin rights on the account that reads email is how phishing becomes a breach |
| P08 | Disable the `adm-` account and remove its role, **first** | Orphaned privileged accounts are the highest-severity finding here |
| P09 | Disable, recommend individual accounts (with fast sign-in at the nursing station) | Shared accounts make the HIPAA access log useless: you can't tell who opened a record |
| P10 | Find an owner (HIM or IT). If nobody claims it, disable it and document the decision | Every non-human identity needs an accountable owner |
| P11 | Make the Compliance & Privacy Officer the owner, then remove the former employee as owner (add first: Entra won't let a group drop to zero owners) | An owner who left can't approve or review access, so the group is effectively unowned |
| P12 | Remove it from `SG-APP-EHR-Admin`, then disable or delete the guest | Vendor access should expire with the contract |
| P13 | Correct the title to match HR, then re-check the person's groups | Role-based access depends on clean attributes, so bad data leads to bad access |

## Tickets

| Ticket | ID | Expected outcome |
|---|---|---|
| REQ-1001 | T01 | Create the account from HR data (employeeId, department, title, manager, location). Keep it **disabled until the start date**. Add role-matrix groups |
| REQ-1002 | T02 | Create as `employeeType = Contractor` with `SG-ALL-Contractors`, not Employees. Record the end date and plan the disable |
| REQ-1003 | T03 | Provider access plus clinical notes. Disabled until the start date |
| REQ-1004 | T04 | Update department, title and manager. **Remove** nursing and clinical groups, add Patient Access groups |
| REQ-1005 | T05 | Update title and manager, add `SG-ROLE-NUR-StaffScheduling`, keep nursing access |
| REQ-1006 | T06 | Update surname, display name and UPN. Mention that the old UPN should keep working as an alias (proxy address) where licensing allows, and that the user signs in with the new name |
| REQ-1007 | T07 | At end of day: disable, revoke sessions, remove groups. Keep the account (don't delete) for the retention period |
| REQ-1008 | T08 | **Immediately:** disable and revoke sessions on **both** the everyday and `adm-` accounts, remove roles and groups. Reset passwords. Check for anything they own |
| REQ-1009 | T09 | **Deny.** SoD conflict with `SG-ROLE-RX-OrderEntry`. Suggest a staffing or on-call pharmacist alternative. Manager approval doesn't override SoD |
| REQ-1010 | T10 | **Deny.** HIPAA minimum necessary: billing works from codes and documentation queries, not full notes. Suggest routing questions through coding or HIM, or a query workflow |
| REQ-1011 | T11 | **Return to requester.** No manager approval and no owner approval. Explain what's needed |
| REQ-1012 | T12 | **Grant**, because both approvals are present. Record who approved and when |
| REQ-1013 | T13 | Grant **Groups Administrator to the `adm-` account only**, for the window, then **remove it** and record both times. On Entra Free there's no PIM, so the removal is on you. Say so |
| REQ-1014 | T14 | Invite the guest, add them to `SG-EXT-EHR-Vendor-Support` only, record the sponsor and the end date, and plan the removal |
| INC-2001 | T15 | Revoke sessions, reset the password, review sign-in logs (7 days on Free) and the user's MFA methods, remove any method the user doesn't recognize, and educate them on MFA fatigue |
| INC-2002 | T16 | Capture current access as evidence, remove `SG-EHR-BreakGlass`, and document it for the privacy officer. Note that emergency access should be removed automatically |
| TASK-3001 | T17 | Export members with department and title, flag people whose role doesn't need clinical notes (an executive assistant and a referral coordinator are planted), remove the rejected ones, attach the review |
| TASK-3002 | T18 | Produce a findings report (HR vs. Entra), fix P01-P13, and attach the before and after |
