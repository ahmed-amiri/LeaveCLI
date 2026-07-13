# LeaveCLI

A PowerShell console app that tracks annual leave balance from a continuous daily accrual model — no spreadsheets. Interactive menu with a first-run setup wizard, plus scriptable direct-report mode.

```
 _                          _____  _     _____
| |                        /  __ \| |   |_   _|
| |     ___  __ ___   _____| /  \/| |     | |
| |    / _ \/ _` \ \ / / _ \ |    | |     | |
| |___|  __/ (_| |\ V /  __/ \__/\| |_____| |_
\_____/\___|\__,_| \_/ \___|\____/\_____/\___/

             Annual Leave Balance Tracker
                  by ahmed-amiri
```

## Features

- **Continuous accrual** — leave builds up daily (`Annual entitlement / days in year × days worked`), not in monthly chunks.
- **Two accrual policies**, set per person: unlimited **carry-over**, or a hard **reset every 1 January**.
- **Configurable entitlement** — not everyone gets 22 days; set your own.
- **One-time setup wizard** — first launch asks for your start date, entitlement, and carry-over policy, then never asks again.
- **Interactive menu**: current balance, balance on any date, next whole-day milestones, month-by-month projection to year end, a leave simulation ("what if I take 3 more days"), recording leave you've actually taken, and a config editor.
- **Scriptable direct mode** — pass parameters for a one-shot report, no menu.
- **Locale-independent dates** — always `DD-MM-YY`, parsed the same way regardless of the machine's regional settings.

## Requirements

- Windows PowerShell 5.1+ (ships with Windows 10/11), or PowerShell 7+.
- No external modules or dependencies.

## Quick Start

```powershell
git clone <this-repo-url>
cd LeaveCLI
.\LeaveCLI.ps1
```

On first launch you'll be walked through a one-time setup:

```
 First-Time Setup
 ────────────────────────────────────────────────────
   Welcome! Let's set up your leave tracker - this only
   needs to be done once.

   Employment start date (dd-MM-yy) [13-07-26]: 01-06-24
   Annual leave entitlement (days per year) [22]: 25
   Does unused leave carry over into the next year? (Y/n): y

   ✓ Setup complete. Saved to LeaveCLI.config.json
```

This saves `LeaveCLI.config.json` next to the script. Every launch after that goes straight to the menu.

## Usage

### Interactive menu

```powershell
.\LeaveCLI.ps1
```

```
 Menu
 ────────────────────────────────────────────────────
   [1] Balance today
   [2] Balance on a specific date
   [3] Next whole leave days
   [4] Projection until year end
   [5] Simulate taking leave
   [6] Full report
   [7] Edit configuration
   [8] Record leave taken
   [Q] Quit
```

| Option | What it does |
|---|---|
| 1 | Shows today's accrued / taken / remaining balance. |
| 2 | Same, for any date you enter (`DD-MM-YY`). |
| 3 | Lists the upcoming dates each whole leave day is earned. |
| 4 | Table of accrued/remaining balance on the 1st of each remaining month, plus year end. |
| 5 | Previews the balance if you took N more days — **never saved**, just a preview. |
| 6 | Runs 1 + 3 + 4 together as one report. |
| 7 | Edit start date, entitlement, taken, and carry-over policy; optionally save. |
| 8 | Adds N days to your recorded leave taken and **saves immediately** — use this after you actually take leave. |

### Direct / scriptable mode

Any of these skip the menu and print a report once:

```powershell
.\LeaveCLI.ps1 -NoMenu                       # today's report
.\LeaveCLI.ps1 -Date "01-09-26"              # balance on a specific date
.\LeaveCLI.ps1 -Date "01-09-26" -Taken 5     # ...assuming 5 days taken by then
.\LeaveCLI.ps1 -SimulateTake 3               # today's balance if 3 more days were taken
.\LeaveCLI.ps1 -ConfigPath "C:\path\other.json"   # use a different config file
```

Direct mode requires a config file to already exist — run the interactive menu once first so the setup wizard can create one.

Full parameter docs:

```powershell
Get-Help .\LeaveCLI.ps1 -Full
```

## Configuration

`LeaveCLI.config.json` lives next to the script and is **not committed to git** (see `.gitignore`) since it holds personal data. Use [`LeaveCLI.config.example.json`](LeaveCLI.config.example.json) as a reference, or just run the script once and let the setup wizard create it for you.

```json
{
  "StartDate": "2025-01-01",
  "AnnualLeave": 22,
  "LeaveTaken": 0,
  "DaysInYear": 365,
  "CarryOver": true
}
```

| Field | Meaning |
|---|---|
| `StartDate` | Employment start date, stored as `yyyy-MM-dd` internally (the app always *displays* `DD-MM-YY`; this field's storage format is just an implementation detail). |
| `AnnualLeave` | Days granted per year. Any positive number — not everyone gets 22. |
| `LeaveTaken` | Running total of days taken. Update it via menu option 8 (add) or 7 (set exactly). |
| `DaysInYear` | Accrual denominator, default `365`. Advanced setting; only edit the JSON directly if you need something else. |
| `CarryOver` | `true` = unused leave accumulates indefinitely. `false` = accrual resets to 0 every 1 January and caps at `AnnualLeave` for that calendar year. |

## Notes on the accrual policies

- **Carry-over**: `Accrued = (AnnualLeave / DaysInYear) × total days employed`, uncapped. Someone two years in with none taken will show more than one year's entitlement.
- **Reset**: `Accrued = (AnnualLeave / DaysInYear) × days since the later of (start date, this Jan 1)`, capped at `AnnualLeave`. `LeaveTaken` is *not* auto-reset on the new year — reset it yourself via option 7 or 8 once your new leave year begins.

## Troubleshooting

### "running scripts is disabled on this system"

```
.\LeaveCLI.ps1 : File C:\...\LeaveCLI.ps1 cannot be loaded because running scripts
is disabled on this system. For more information, see about_Execution_Policies at
https:/go.microsoft.com/fwlink/?LinkID=135170.
```

This isn't specific to LeaveCLI — Windows blocks *all* local `.ps1` scripts by default. Fix it once, for your user account only (doesn't need admin, doesn't affect other users on the machine):

```powershell
Set-ExecutionPolicy -Scope CurrentUser RemoteSigned
```

You'll be asked to confirm; type `Y`. `RemoteSigned` allows scripts you wrote or downloaded locally (like this one, after cloning) to run, while still requiring a digital signature for scripts downloaded directly from the internet.

**One-off alternative**, if you'd rather not change the policy at all:

```powershell
powershell -ExecutionPolicy Bypass -File .\LeaveCLI.ps1
```

### "the file is not digitally signed" / "not recognized as trusted"

You'll see this instead of the message above if you downloaded the repo as a **ZIP** (rather than `git clone`) — Windows tags files extracted from a downloaded ZIP as coming from the internet, so even `RemoteSigned` blocks them until you unblock the file:

```powershell
Unblock-File .\LeaveCLI.ps1
```

Then run it normally.

## Author

ahmed-amiri
