# Security posture: how the findings were handled

Defender for Cloud's free tier compared the lab with the Microsoft cloud security benchmark and gave 13
recommendations. Each one got a decision: fix it, or accept it with a reason. Paid plans and paid networking are out
of scope for a lab.

| Kind of recommendation | Decision | Why |
| --- | --- | --- |
| Security contact and alert emails | **fixed** | free, and an alert that nobody receives is useless |
| Key Vault audit logs | **fixed** | they show who used which key; 30 days, with a daily limit |
| Private endpoints and network rules for state and keys | accepted | runners of GitHub have changing addresses, and private endpoints cost money every month. Access is decided by identity: Entra ID only, no account keys, a read-only CI role and tokens that last minutes |
| Paid Defender plans | accepted | they cost money; the free tier made this report |

## Accepted does not mean forgotten

The accepted network risks are recorded in Azure Policy as **Waiver** exemptions, in code
(`azurerm_resource_policy_exemption.waiver` in `bootstrap/main.tf`). Each one has its reason and an end date, so it
comes back for review after a year.

## Lesson

A recommendation that stays open after a fix is not proof that the fix failed. Look at the last evaluation time of the
policy first, and start a new evaluation (`az policy state trigger-scan`) instead of guessing.

## In production this would differ

Private endpoints for Key Vault and storage, CI runners inside the network, the paid Defender plans, and a second
owner for emergencies.
