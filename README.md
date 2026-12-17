# mathomia-agent

Hardware inventory agents for **Mathomia** (see `mathomia-worker` for the full
system overview). Two implementations with the same payload format:

- `windows/agent.ps1` — PowerShell + CIM/WMI
- `linux/agent.sh` — bash + `dmidecode` / `lsblk` / `lspci` + `jq`

Each agent runs **hourly**, collects CPU, RAM (per-stick), motherboard, disks
and GPUs, and POSTs the payload to the Worker. There is no inbound connection
to the machines.

## Install

Public installer page: `https://agent.mathomia.com` (served by
`nroen/mathomia-installer-page`). The Worker reads artifacts from the
`mathomia-agents` R2 bucket and falls back to raw GitHub files if missing.

### Distribution

Every push to `main` that touches `linux/agent.sh`, `windows/agent.ps1` or an
installer runs `.github/workflows/publish.yml`, which builds version stamped
artifacts and uploads them to Cloudflare R2 (bucket `mathomia-agents`):

| Path | Meaning |
| --- | --- |
| `https://agent.mathomia.com/linux` | latest Linux installer |
| `https://agent.mathomia.com/win` | latest Windows installer |
| `https://agent.mathomia.com/agent/linux` | latest Linux agent (self-update URL) |
| `https://agent.mathomia.com/agent/windows` | latest Windows agent (self-update URL) |
| `https://agent.mathomia.com/agent/linux?v=<version>` | pinned Linux agent, immutable cache |
| `https://agent.mathomia.com/agent/windows?v=<sha7>` | pinned Windows agent, immutable cache |
| `https://agent.mathomia.com/manifest.json` | current versions, sha256 and publish time |

R2 layout: `linux/agent.sh`, `linux/versions/<version>/agent.sh`,
`windows/agent.ps1`, `windows/versions/<sha7>/agent.ps1`,
`install/linux.sh`, `install/windows.ps1`, `manifest.json`.

The installed runners fetch the latest agent from
`agent.mathomia.com/agent/{linux,windows}` and fall back to GitHub raw if
Cloudflare is unreachable. Moving or renaming GitHub repos therefore does not
break existing agents — only CI publishing needs to be updated. The legacy
`release` branch (`.github/workflows/release.yml`) is kept so old installs that
still point at GitHub keep updating until they re-run the installer.

**Linux (root):**
```bash
curl -s https://agent.mathomia.com/linux | sudo bash
```
Installs to `/usr/local/bin/mathomia/agent.sh` + `run.sh`, creates a cron job
(`0 * * * *`) and runs the first scan immediately.

**Windows (PowerShell as Administrator):**
```powershell
irm https://agent.mathomia.com/win | iex
```
Installs to `C:\Program Files\MathomiaAgent\agent.ps1` + `run.ps1` and creates
the scheduled task `MathomiaAgent` (hourly, SYSTEM).

Both installers are idempotent — re-running them updates the installation and
schedules without duplicating jobs.

## Self-updating runners

Cron / Task Scheduler run a small wrapper, not the agent directly:

- `run.sh` / `run.ps1` fetch the latest script before every run
  (`release/agent.sh` for Linux, `main/windows/agent.ps1` for Windows), validate
  it, replace the local copy atomically and execute it. If the download fails
  the previous local copy is used.
- Linux uses `flock` to prevent overlapping runs.
- So a push to `nroen/mathomia-agent` reaches all machines at their next hourly
  run without touching them. (Existing installations from before this wrapper
  need the installer re-run once.)

A GitHub Actions workflow (`Auto-Version Agent`) injects the date + commit
(`AGENT_VERSION=YYYY.MM.DD-<sha>`, `COMMIT_HASH=<sha>`) into `linux/agent.sh`
and publishes it to the `release` branch on every push that touches it.

## Payload

POST to the Worker root (`https://mathomia-worker.nrcignis.workers.dev/`):

```json
{
  "server_name": "JETFIRE",
  "hardware_uuid": "…",
  "agent_version": "1.1.0",
  "commit_hash": "a1b2c3d",
  "cpu_model": "12th Gen Intel(R) Core(TM) i5-12400T",
  "total_ram_bytes": 34359738368,
  "os_type": "windows",
  "os_version": "Microsoft Windows 11 Pro (Build 26300)",
  "hardware_json": {
    "motherboard": { "vendor": "Lenovo", "model": "…", "hardware_uuid": "…", "serial_number": "…" },
    "processors": [{ "model": "…", "vendor": "Intel", "cores": 6 }],
    "memory": [
      { "model": "KF556S40-16", "vendor": "Kingston", "type": "DDR5",
        "form_factor": "SO-DIMM", "speed": "5600 MHz",
        "part_number": "KF556S40-16", "serial_number": "…" }
    ],
    "disks": [{ "model": "SAMSUNG MZVLB512HBJQ-000L7", "type": "NVMe",
                "size_bytes": 512105932800, "serial_number": "…" }],
    "graphics": [{ "model": "Intel UHD Graphics", "vendor": "Intel" }]
  }
}
```

Notes:

- **`form_factor`** for memory: Windows reads `Win32_PhysicalMemory.FormFactor`
  (8 = `DIMM`, 12 = `SO-DIMM`); Linux reads `Form Factor:` from
  `dmidecode -t memory` (SODIMM / DIMM). Older Linux payloads only had the slot
  locator in `model` (`RAM Stick (ChannelA-DIMM0)`), which the Worker still
  interprets.
- **`agent_version` / `commit_hash`** are the stamp stored on every
  `server_hardware` row (`agent_version`, `agent_commit`) and shown on the
  dashboard card. On Windows `commit_hash` is the first 7 chars of the SHA-256
  of the script file itself; on Linux it is the git commit injected by CI.
- Sizes are bytes; strings are trimmed. Windows uses `size` for RAM, Linux uses
  `size_bytes` — the Worker accepts both.
- `os_type` is one of `windows`, `linux` or `proxmox` (used for the icon/colour
  on the dashboard).
- An error payload (`"type": "error_report"`, `"error_message": "…"`) marks the
  row as `status = 'error'` instead of overwriting it with empty hardware.

## Repo layout

```
windows/agent.ps1     Windows agent (CIM)
linux/agent.sh        Linux agent (dmidecode, lsblk, lspci, jq)
linux/detect_*.sh     legacy helper modules (not used by the all-in-one agent)
get-mathomia.ps1      Windows installer + scheduled task
get-mathomia.sh       Linux installer + cron
.github/workflows/release.yml   Linux release publishing
```

Requirements: Linux needs `curl`, `jq`, `dmidecode`, `lsblk`, `lspci` (installer
installs `curl`/`jq`); Windows needs PowerShell with CIM access (standard on
Windows 10/11).
