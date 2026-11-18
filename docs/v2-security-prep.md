# V2 security deployment status

| Thông tin | Giá trị |
|---|---|
| VM | `lab-web01` (Ubuntu 22.04.5 LTS) |
| Cập nhật lần cuối | 18/11/2026 |

This document records the V2 security work applied on VM1 and the commands used to verify it. It does not contain application or database credentials.

## Fail2ban SSH jail

Installed and enabled Fail2ban. The deployed override is `/etc/fail2ban/jail.d/sshd.local` and matches `configs/fail2ban/sshd.local`.

- Jail: `sshd`
- Threshold: 5 failures in 10 minutes
- Ban duration: 1 hour
- Validation: `sudo fail2ban-client -t` succeeded; `sudo fail2ban-client status sshd` showed the jail active.

## Auditd account-file rules

Installed and enabled auditd. The deployed rules are represented by:

- `configs/auditd/50-identity-files.rules`: watches writes and attribute changes to `/etc/passwd` and `/etc/shadow` with key `identity-files`.
- `configs/auditd/99-finalize.rules`: contains `-e 1` to enable kernel auditing when rules load.

Verification on VM1 showed `auditctl -s` with `enabled 1`, `auditctl -l` with both watch rules, and `/etc/audit/audit.rules` containing both rules plus `-e 1`. Persistence across an actual reboot has not yet been checked.

## Lynis baseline and follow-up

Installed Lynis 3.0.7 and ran `sudo lynis audit system` before and after the V2 remediations.

| Scan | Hardening index | Warnings | Suggestions |
|---|---:|---:|---:|
| Baseline | 58 | 1 (`PKGS-7392`) | 54 |
| After remediation | 60 | 1 (`PKGS-7392`) | 52 |

The weak-protocol suggestion under `HTTP-6710` disappeared after changing the global Nginx `ssl_protocols` directive to `TLSv1.2 TLSv1.3`. One generic SSL suggestion remains.

## Package updates

A simulation with `sudo apt-get -s upgrade` reported 67 packages to upgrade, 0 new packages, 0 removals, and 4 held-back packages. The list includes Tailscale and network/system packages. The upgrade was not applied; it is pending a maintenance window agreed with the lead.

## Remaining integration dependency

Nginx proxies to the Gunicorn service at `127.0.0.1:8000`. The static status page and HTTP-to-HTTPS redirect responded correctly. The app's `/health` endpoint returned HTTP 503 because PostgreSQL rejected the configured password for role `labapp`; V3/V4 need to synchronize the application and database configuration before end-to-end app checks.

UFW and SSH hardening remain with V1 per the group assignment.
