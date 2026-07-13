<#
.SYNOPSIS
    LeaveCLI - annual leave balance calculator with continuous accrual.

.DESCRIPTION
    Calculates annual leave accrued from an employment start date. Two
    accrual policies are supported, chosen per person in the config:

        Carry-over (CarryOver = true):
            Accrued = (AnnualLeave / DaysInYear) * DaysWorked
            grows without limit for as long as leave goes unused.

        Reset each year (CarryOver = false):
            Accrued resets to 0 every 1 January and grows back up to
            AnnualLeave by the end of that calendar year.

        Remaining = Accrued - LeaveTaken

    Run without parameters to get an interactive menu (balance lookups,
    projections, leave simulation, recording leave taken, config editing).
    The first time it is run with no existing config file, a one-time
    setup wizard asks for the employment start date, annual entitlement,
    and carry-over policy, then saves them so future launches go straight
    to the menu.

    Pass parameters for a direct, non-interactive report suitable for
    scripting; this mode requires a config file to already exist (run the
    interactive menu once first to create one).

    All dates are entered and displayed as DD-MM-YY (e.g. 13-07-26),
    parsed independently of the local system culture so behaviour is the
    same for every user regardless of locale. All leave-day values are
    rounded to two decimals.

    Configuration is read from LeaveCLI.config.json next to the script
    (or from a file supplied via -ConfigPath).

.PARAMETER Date
    Calculation date for a direct report, format DD-MM-YY (e.g. 13-07-26).
    Implies non-interactive mode.

.PARAMETER Taken
    Overrides the total leave taken from the configuration for this run.
    Implies non-interactive mode.

.PARAMETER SimulateTake
    Simulates taking this many additional leave days on top of the
    configured (or overridden) amount. Implies non-interactive mode.

.PARAMETER NoMenu
    Prints the full report for today and exits, skipping the menu.

.PARAMETER ConfigPath
    Path to a JSON configuration file. See LeaveCLI.config.json for
    the expected format. Works in both modes.

.EXAMPLE
    .\LeaveCLI.ps1

    First run: walks through one-time setup, then opens the interactive
    menu. Later runs: opens the interactive menu directly.

.EXAMPLE
    .\LeaveCLI.ps1 -NoMenu

    Full report (balance, next earned days, projection) as of today.

.EXAMPLE
    .\LeaveCLI.ps1 -Date "01-09-26"

    Balance as of 1 September 2026.

.EXAMPLE
    .\LeaveCLI.ps1 -Date "01-09-26" -Taken 5

    Balance on that date assuming 5 days taken in total.

.EXAMPLE
    .\LeaveCLI.ps1 -SimulateTake 3

    Balance today if 3 more days of leave were taken.

.NOTES
    Author: ahmed-amiri

    Extension points: per-employee config blocks, public-holiday awareness,
    capped (rather than all-or-nothing) year-end carry-over, multiple leave
    types, CSV/JSON export. The calculation functions are presentation-free,
    so new output formats or policies only require a new Get-*/Show-* pair.
#>
#Requires -Version 5.1
[CmdletBinding()]
param(
    [Parameter(Position = 0)]
    [string]$Date,

    [ValidateRange(0, 366)]
    [double]$Taken,

    [ValidateRange(0, 366)]
    [double]$SimulateTake = 0,

    [switch]$NoMenu,

    [ValidateNotNullOrEmpty()]
    [string]$ConfigPath
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

# ---------------------------------------------------------------------------
# Glyphs and layout constants (built from code points so the file is ASCII)
# ---------------------------------------------------------------------------
$script:Glyph = @{
    Check  = [string][char]0x2713   # check mark
    Bullet = [string][char]0x2022   # bullet
    Block  = [string][char]0x2588   # full block (progress bar fill)
    Shade  = [string][char]0x2591   # light shade (progress bar track)
    HLine  = [string][char]0x2500   # horizontal line
}
$script:ReportWidth = 52

# All user-facing dates use this exact, locale-independent format.
$script:DateFormat = 'dd-MM-yy'

$script:Logo = @'
 _                          _____  _     _____
| |                        /  __ \| |   |_   _|
| |     ___  __ ___   _____| /  \/| |     | |
| |    / _ \/ _` \ \ / / _ \ |    | |     | |
| |___|  __/ (_| |\ V /  __/ \__/\| |_____| |_
\_____/\___|\__,_| \_/ \___|\____/\_____/\___/

             Annual Leave Balance Tracker
                  by ahmed-amiri
'@

# ---------------------------------------------------------------------------
# Configuration
# ---------------------------------------------------------------------------
function Get-ConfigValue {
    <# Returns a property from a config object, or a fallback when absent. #>
    param($Object, [string]$Name, $Default)

    $prop = $Object.PSObject.Properties[$Name]
    if ($null -ne $prop -and $null -ne $prop.Value) { return $prop.Value }
    return $Default
}

function Get-DefaultConfigPath {
    <# Location used when no -ConfigPath is given: next to the script. #>
    return (Join-Path $PSScriptRoot 'LeaveCLI.config.json')
}

function Test-LeaveConfigExists {
    <# True when a config file is present at -Path, or the default location. #>
    param([string]$Path)

    if ($Path) { return (Test-Path $Path) }
    return (Test-Path (Get-DefaultConfigPath))
}

function Get-LeaveConfig {
    <#
    .SYNOPSIS
        Loads and validates the leave configuration.
    .DESCRIPTION
        Resolution order: explicit -Path, then LeaveCLI.config.json next to
        the script. There is no built-in fallback data - every person's
        start date, entitlement, and policy are personal, so a config file
        must exist (the interactive menu's first-run setup creates one).
        Missing optional keys in a config file fall back to sane defaults,
        so partial config files are valid.
    #>
    [CmdletBinding()]
    param([string]$Path)

    if (-not $Path) {
        $candidate = Get-DefaultConfigPath
        if (Test-Path $candidate) { $Path = $candidate }
    }

    if (-not $Path -or -not (Test-Path $Path)) {
        throw "No configuration found. Run '.\LeaveCLI.ps1' without parameters to complete first-time setup, or pass -ConfigPath to an existing config file."
    }

    $raw = Get-Content -Path $Path -Raw | ConvertFrom-Json

    $startDateRaw = Get-ConfigValue $raw 'StartDate' $null
    if (-not $startDateRaw) { throw "Configuration file '$Path' is missing 'StartDate'." }

    $config = [pscustomobject]@{
        StartDate   = [datetime]::ParseExact([string]$startDateRaw, 'yyyy-MM-dd', [cultureinfo]::InvariantCulture)
        AnnualLeave = [double](Get-ConfigValue $raw 'AnnualLeave' 22)
        LeaveTaken  = [double](Get-ConfigValue $raw 'LeaveTaken'  0)
        DaysInYear  = [double](Get-ConfigValue $raw 'DaysInYear'  365)
        CarryOver   = [bool](Get-ConfigValue $raw 'CarryOver' $true)
        Source      = $Path
    }

    if ($config.AnnualLeave -le 0) { throw "AnnualLeave must be positive (got $($config.AnnualLeave))." }
    if ($config.DaysInYear  -le 0) { throw "DaysInYear must be positive (got $($config.DaysInYear))." }
    if ($config.LeaveTaken  -lt 0) { throw "LeaveTaken cannot be negative (got $($config.LeaveTaken))." }

    return $config
}

function Save-LeaveConfig {
    <#
    .SYNOPSIS
        Persists the configuration as JSON and returns the saved path.
    .DESCRIPTION
        StartDate is stored as unambiguous ISO 8601 (yyyy-MM-dd) inside the
        JSON file itself - only what's shown to the user is DD-MM-YY.
    #>
    param($Config, [string]$Path)

    if (-not $Path) { $Path = Get-DefaultConfigPath }

    $payload = [ordered]@{
        StartDate   = $Config.StartDate.ToString('yyyy-MM-dd')
        AnnualLeave = $Config.AnnualLeave
        LeaveTaken  = $Config.LeaveTaken
        DaysInYear  = $Config.DaysInYear
        CarryOver   = [bool]$Config.CarryOver
    }
    $payload | ConvertTo-Json | Set-Content -Path $Path -Encoding UTF8
    return $Path
}

# ---------------------------------------------------------------------------
# Calculation (no console output in this section)
# ---------------------------------------------------------------------------
function Get-AccruedLeave {
    <#
    .SYNOPSIS
        Raw (unrounded) leave accrued on a given date.
    .DESCRIPTION
        DaysWorked is always total tenure since the start date (for
        display). Accrued depends on the person's policy:
          - CarryOver: grows continuously since the start date, uncapped.
          - Reset:     grows since the later of the start date or the
                       current calendar year's 1 January, capped at the
                       annual entitlement.
        Dates before the start date accrue nothing.
    #>
    param($Config, [datetime]$AsOf)

    $totalDaysWorked = ($AsOf.Date - $Config.StartDate.Date).Days
    if ($totalDaysWorked -lt 0) { $totalDaysWorked = 0 }

    $rate = $Config.AnnualLeave / $Config.DaysInYear

    if ($Config.CarryOver) {
        $accrued = $rate * $totalDaysWorked
    }
    else {
        $yearStart = [datetime]::new($AsOf.Year, 1, 1)
        if ($Config.StartDate.Date -gt $yearStart) { $yearStart = $Config.StartDate.Date }

        $daysThisYear = ($AsOf.Date - $yearStart).Days
        if ($daysThisYear -lt 0) { $daysThisYear = 0 }

        $accrued = [math]::Min($rate * $daysThisYear, $Config.AnnualLeave)
    }

    return [pscustomobject]@{
        DaysWorked = $totalDaysWorked
        Accrued    = $accrued
    }
}

function Get-LeaveBalance {
    <#
    .SYNOPSIS
        Complete balance snapshot for a date, rounded to two decimals.
    #>
    param($Config, [datetime]$AsOf, [double]$LeaveTaken)

    $accrual = Get-AccruedLeave -Config $Config -AsOf $AsOf

    return [pscustomobject]@{
        AsOf        = $AsOf.Date
        StartDate   = $Config.StartDate.Date
        DaysWorked  = $accrual.DaysWorked
        AnnualLeave = $Config.AnnualLeave
        CarryOver   = $Config.CarryOver
        Accrued     = [math]::Round($accrual.Accrued, 2)
        Taken       = [math]::Round($LeaveTaken, 2)
        Remaining   = [math]::Round($accrual.Accrued - $LeaveTaken, 2)
    }
}

function Get-LeaveMilestone {
    <#
    .SYNOPSIS
        Dates on which the next whole leave days are earned.
    .DESCRIPTION
        Solves the accrual formula for the first day on which N whole days
        have been accrued: DaysNeeded = ceiling(N * DaysInYear / AnnualLeave),
        counted from the same anchor date Get-AccruedLeave uses for the
        person's policy (start date for carry-over, current year-start for
        reset). Under the reset policy, milestones stop at the entitlement
        cap for the current year; under carry-over there is no cap.
    #>
    param($Config, [datetime]$AsOf, [int]$Count = 6)

    $accruedNow = (Get-AccruedLeave -Config $Config -AsOf $AsOf).Accrued
    $first      = [int][math]::Floor($accruedNow) + 1

    if ($Config.CarryOver) {
        $anchor = $Config.StartDate.Date
        $last   = $first + $Count - 1
    }
    else {
        $yearStart = [datetime]::new($AsOf.Year, 1, 1)
        if ($Config.StartDate.Date -gt $yearStart) { $yearStart = $Config.StartDate.Date }
        $anchor = $yearStart
        $last   = [int][math]::Min($first + $Count - 1, [math]::Floor($Config.AnnualLeave))
    }

    for ($n = $first; $n -le $last; $n++) {
        $daysNeeded = [int][math]::Ceiling($n * $Config.DaysInYear / $Config.AnnualLeave)
        $earnedOn   = $anchor.AddDays($daysNeeded)
        [pscustomobject]@{
            WholeDays   = $n
            Date        = $earnedOn
            DaysFromNow = ($earnedOn - $AsOf.Date).Days
        }
    }
}

function Get-MonthlyProjection {
    <#
    .SYNOPSIS
        Balance on the first of each remaining month plus year end.
    #>
    param($Config, [datetime]$From, [double]$LeaveTaken)

    $cursor = New-Object datetime($From.Year, $From.Month, 1)
    while ($cursor.Year -eq $From.Year) {
        Get-LeaveBalance -Config $Config -AsOf $cursor -LeaveTaken $LeaveTaken
        $cursor = $cursor.AddMonths(1)
    }
    Get-LeaveBalance -Config $Config -AsOf (New-Object datetime($From.Year, 12, 31)) -LeaveTaken $LeaveTaken
}

# ---------------------------------------------------------------------------
# Presentation
# ---------------------------------------------------------------------------
function Format-LeaveDate {
    param([datetime]$Date)
    return $Date.ToString($script:DateFormat, [cultureinfo]::InvariantCulture)
}

function Format-LeaveNumber {
    param([double]$Value)
    return $Value.ToString('0.00', [cultureinfo]::InvariantCulture)
}

function Get-BalanceColor {
    <# Green when comfortably positive, yellow when low, red when overdrawn. #>
    param([double]$Remaining)
    if ($Remaining -lt 0) { return 'Red' }
    if ($Remaining -lt 1) { return 'Yellow' }
    return 'Green'
}

function Get-BarString {
    <# Fixed-width progress bar: filled blocks over a shaded track. #>
    param([double]$Value, [double]$Max, [int]$Width = 26)

    # Note: literals must be doubles, otherwise PowerShell binds the
    # Min(int, int) overload and truncates the ratio to 0.
    $ratio = 0.0
    if ($Max -gt 0) { $ratio = [math]::Max(0.0, [math]::Min($Value / $Max, 1.0)) }
    $filled = [int][math]::Round($ratio * $Width)

    return ($script:Glyph.Block * $filled) + ($script:Glyph.Shade * ($Width - $filled))
}

function Write-Section {
    param([string]$Title)
    Write-Host ''
    Write-Host " $Title" -ForegroundColor Cyan
    Write-Host (' ' + $script:Glyph.HLine * $script:ReportWidth) -ForegroundColor DarkGray
}

function Write-Row {
    param([string]$Label, [string]$Value, [ConsoleColor]$ValueColor = 'White')
    Write-Host ("   {0}" -f $Label.PadRight(16)) -ForegroundColor Gray -NoNewline
    Write-Host ": $Value" -ForegroundColor $ValueColor
}

function Show-Banner {
    <# LeaveCLI logo, subtitle, and author credit. #>
    Write-Host ''
    Write-Host $script:Logo -ForegroundColor Cyan
}

function Show-Balance {
    param($Balance, [double]$Simulated)

    Write-Section "Balance as of $(Format-LeaveDate $Balance.AsOf)"

    $policyText = if ($Balance.CarryOver) { 'Carries over each year' } else { 'Resets on 1 January' }

    Write-Row 'Start Date'   (Format-LeaveDate $Balance.StartDate)
    Write-Row 'Days Worked'  $Balance.DaysWorked
    Write-Row 'Entitlement'  "$($Balance.AnnualLeave) days / year"
    Write-Row 'Policy'       $policyText
    Write-Row 'Accrued'      (Format-LeaveNumber $Balance.Accrued) 'Cyan'
    if ($Simulated -gt 0) {
        Write-Row 'Taken' ("{0}  (includes simulated +{1})" -f (Format-LeaveNumber $Balance.Taken), $Simulated) 'Yellow'
    }
    else {
        Write-Row 'Taken' (Format-LeaveNumber $Balance.Taken)
    }
    $suffix = ''
    if ($Balance.Remaining -ge 0) { $suffix = ' ' + $script:Glyph.Check }
    Write-Row 'Remaining' ((Format-LeaveNumber $Balance.Remaining) + $suffix) (Get-BalanceColor $Balance.Remaining)

    Write-Host ''
    Write-Host ("   Accrual  [{0}] {1} / {2}" -f (Get-BarString $Balance.Accrued $Balance.AnnualLeave),
        (Format-LeaveNumber $Balance.Accrued), $Balance.AnnualLeave) -ForegroundColor DarkCyan

    if ($Balance.Remaining -lt 0) {
        Write-Host ("   Warning: balance is overdrawn by {0} days." -f (Format-LeaveNumber ([math]::Abs($Balance.Remaining)))) -ForegroundColor Red
    }
}

function Show-Milestones {
    param($Milestones, [datetime]$AsOf)

    Write-Section 'Next Whole Leave Days'

    if (-not $Milestones) {
        Write-Host '   Full entitlement already accrued.' -ForegroundColor Green
        return
    }

    foreach ($m in $Milestones) {
        $line = "   {0} {1,2} days earned : {2}" -f $script:Glyph.Bullet, $m.WholeDays, (Format-LeaveDate $m.Date)
        Write-Host $line -ForegroundColor White
    }

    $next = $Milestones | Select-Object -First 1
    if ($next.DaysFromNow -le 0) {
        Write-Host ("   {0} Day {1} is already earned." -f $script:Glyph.Check, $next.WholeDays) -ForegroundColor Green
    }
    else {
        Write-Host ''
        Write-Host ("   {0} Next leave day in {1} day(s)" -f $script:Glyph.Check, $next.DaysFromNow) -ForegroundColor Green
    }
}

function Show-Projection {
    param($Rows)

    Write-Section 'Projection Until Year End'

    Write-Host ('   {0,-10} {1,9} {2,11}' -f 'Date', 'Accrued', 'Remaining') -ForegroundColor Gray
    Write-Host ('   ' + $script:Glyph.HLine * 32) -ForegroundColor DarkGray

    foreach ($row in $Rows) {
        Write-Host ('   {0,-10}' -f (Format-LeaveDate $row.AsOf)) -NoNewline
        Write-Host ('{0,9}' -f (Format-LeaveNumber $row.Accrued)) -ForegroundColor Cyan -NoNewline
        Write-Host ('{0,11}' -f (Format-LeaveNumber $row.Remaining)) -ForegroundColor (Get-BalanceColor $row.Remaining)
    }
}

function Show-FullReport {
    param($Config, [datetime]$AsOf, [double]$LeaveTaken, [double]$Simulated = 0)

    $balance    = Get-LeaveBalance -Config $Config -AsOf $AsOf -LeaveTaken $LeaveTaken
    $milestones = @(Get-LeaveMilestone -Config $Config -AsOf $AsOf)
    $projection = @(Get-MonthlyProjection -Config $Config -From $AsOf -LeaveTaken $LeaveTaken)

    Show-Balance    -Balance $balance -Simulated $Simulated
    Show-Milestones -Milestones $milestones -AsOf $AsOf
    Show-Projection -Rows $projection
    Write-Host ''
}

# ---------------------------------------------------------------------------
# Interactive mode
# ---------------------------------------------------------------------------
function Clear-Screen {
    <# Clear-Host throws when output is redirected; ignore that case. #>
    try { Clear-Host } catch { }
}

function Wait-Continue {
    Write-Host ''
    [void](Read-Host '   Press Enter to return to the menu')
}

function ConvertTo-LeaveDate {
    <# Strict DD-MM-YY parse. Returns $null (via [ref]) instead of throwing. #>
    param([string]$Text, [ref]$Result)

    $parsed = [datetime]::MinValue
    $ok = [datetime]::TryParseExact($Text, $script:DateFormat, [cultureinfo]::InvariantCulture,
              [System.Globalization.DateTimeStyles]::None, [ref]$parsed)
    if ($ok) { $Result.Value = $parsed.Date }
    return $ok
}

function Read-DateInput {
    <# Prompts for a date; Enter accepts the default. Re-asks on bad input. #>
    param([string]$Prompt, [datetime]$Default, [datetime]$Minimum)

    while ($true) {
        $raw = Read-Host ("   {0} ({1}) [{2}]" -f $Prompt, $script:DateFormat, (Format-LeaveDate $Default))
        if ([string]::IsNullOrWhiteSpace($raw)) { return $Default.Date }

        $parsed = [datetime]::MinValue
        if (-not (ConvertTo-LeaveDate -Text $raw.Trim() -Result ([ref]$parsed))) {
            Write-Host ("   Invalid date, expected format {0} (e.g. 13-07-26)." -f $script:DateFormat) -ForegroundColor Red
            continue
        }
        if ($parsed.Date -lt $Minimum.Date) {
            Write-Host ("   Date must be on or after {0}." -f (Format-LeaveDate $Minimum)) -ForegroundColor Red
            continue
        }
        return $parsed.Date
    }
}

function Read-NumberInput {
    <# Prompts for a non-negative number; Enter accepts the default. #>
    param([string]$Prompt, [double]$Default = 0, [double]$Minimum = 0)

    while ($true) {
        $raw = Read-Host ("   {0} [{1}]" -f $Prompt, $Default)
        if ([string]::IsNullOrWhiteSpace($raw)) { return $Default }

        $parsed = 0.0
        $ok = [double]::TryParse($raw.Trim(), [System.Globalization.NumberStyles]::Float,
                  [cultureinfo]::InvariantCulture, [ref]$parsed)
        if ($ok -and $parsed -ge $Minimum) { return $parsed }
        Write-Host ("   Enter a number greater than or equal to {0}." -f $Minimum) -ForegroundColor Red
    }
}

function Read-YesNoInput {
    <# Prompts for a yes/no answer; Enter accepts the default. #>
    param([string]$Prompt, [bool]$Default)

    $hint = if ($Default) { 'Y/n' } else { 'y/N' }
    $raw  = Read-Host ("   {0} ({1})" -f $Prompt, $hint)
    if ([string]::IsNullOrWhiteSpace($raw)) { return $Default }
    return [bool]($raw.Trim() -match '^(y|yes)$')
}

function Write-MenuItem {
    param([string]$Key, [string]$Text)
    Write-Host ('   [{0}] ' -f $Key) -ForegroundColor Yellow -NoNewline
    Write-Host $Text -ForegroundColor White
}

function Show-MenuScreen {
    <# Draws the main menu with a one-line balance summary. #>
    param($Config)

    Clear-Screen
    Show-Banner

    $today   = (Get-Date).Date
    $balance = Get-LeaveBalance -Config $Config -AsOf $today -LeaveTaken $Config.LeaveTaken
    Write-Host ''
    Write-Host ('   Today {0}   Accrued {1} Days   ' -f (Format-LeaveDate $today),
        (Format-LeaveNumber $balance.Accrued)) -ForegroundColor DarkGray -NoNewline
    Write-Host ('Remaining {0} Days' -f (Format-LeaveNumber $balance.Remaining)) -ForegroundColor (Get-BalanceColor $balance.Remaining)

    Write-Section 'Menu'
    Write-MenuItem '1' 'Balance today'
    Write-MenuItem '2' 'Balance on a specific date'
    Write-MenuItem '3' 'Next whole leave days'
    Write-MenuItem '4' 'Projection until year end'
    Write-MenuItem '5' 'Simulate taking leave'
    Write-MenuItem '6' 'Full report'
    Write-MenuItem '7' 'Edit configuration'
    Write-MenuItem '8' 'Record leave taken'
    Write-MenuItem 'Q' 'Quit'
    Write-Host ''
}

function Invoke-FirstRunSetup {
    <#
    .SYNOPSIS
        One-time wizard that collects the personal details LeaveCLI needs
        and saves them to a config file. Runs only when no config file
        exists yet; every later launch skips straight to the menu.
    #>
    param([string]$SavePath)

    Clear-Screen
    Show-Banner
    Write-Section 'First-Time Setup'
    Write-Host "   Welcome! Let's set up your leave tracker - this only" -ForegroundColor White
    Write-Host '   needs to be done once.' -ForegroundColor White
    Write-Host ''

    $startDate   = Read-DateInput   -Prompt 'Employment start date' -Default (Get-Date).Date -Minimum ([datetime]::MinValue)
    $annualLeave = Read-NumberInput -Prompt 'Annual leave entitlement (days per year)' -Default 22 -Minimum 0.01
    $carryOver   = Read-YesNoInput  -Prompt 'Does unused leave carry over into the next year?' -Default $true

    $config = [pscustomobject]@{
        StartDate   = $startDate
        AnnualLeave = $annualLeave
        LeaveTaken  = 0
        DaysInYear  = 365
        CarryOver   = $carryOver
    }

    $savedTo = Save-LeaveConfig -Config $config -Path $SavePath
    $config | Add-Member -NotePropertyName Source -NotePropertyValue $savedTo -Force

    Write-Host ''
    Write-Host ("   {0} Setup complete. Saved to {1}" -f $script:Glyph.Check, $savedTo) -ForegroundColor Green
    Wait-Continue

    return $config
}

function Invoke-ConfigEditor {
    <#
    .SYNOPSIS
        Interactively edits the configuration; optionally saves it to JSON.
    .DESCRIPTION
        Enter keeps the current value. Returns the (possibly updated) config
        object so the menu session continues with the new values even when
        the user chooses not to save.
    #>
    param($Config, [string]$SavePath)

    Write-Section 'Edit Configuration'
    Write-Host '   Press Enter to keep the current value.' -ForegroundColor DarkGray
    Write-Host ''

    $startDate   = Read-DateInput   -Prompt 'Employment start date' -Default $Config.StartDate -Minimum ([datetime]::MinValue)
    $annualLeave = Read-NumberInput -Prompt 'Annual leave entitlement (days)' -Default $Config.AnnualLeave -Minimum 0.01
    $leaveTaken  = Read-NumberInput -Prompt 'Leave already taken (days)' -Default $Config.LeaveTaken -Minimum 0
    $carryOver   = Read-YesNoInput  -Prompt 'Does unused leave carry over into the next year?' -Default $Config.CarryOver

    $updated = [pscustomobject]@{
        StartDate   = $startDate
        AnnualLeave = $annualLeave
        LeaveTaken  = $leaveTaken
        DaysInYear  = $Config.DaysInYear
        CarryOver   = $carryOver
        Source      = $Config.Source
    }

    $save = Read-YesNoInput -Prompt 'Save to config file?' -Default $false
    if ($save) {
        $savedTo = Save-LeaveConfig -Config $updated -Path $SavePath
        $updated.Source = $savedTo
        Write-Host ("   {0} Saved to {1}" -f $script:Glyph.Check, $savedTo) -ForegroundColor Green
    }
    else {
        Write-Host '   Changes kept for this session only (not saved).' -ForegroundColor Yellow
    }

    return $updated
}

function Invoke-RecordLeaveTaken {
    <#
    .SYNOPSIS
        Adds days to the running LeaveTaken total and saves the config.
    .DESCRIPTION
        Unlike Simulate (a hypothetical preview, never saved) or Edit
        Configuration (sets the absolute total), this adds N days on top
        of whatever is already recorded and persists the result - the
        normal path for "I just took some leave, log it."
    #>
    param($Config, [string]$SavePath, [datetime]$Today)

    Write-Section 'Record Leave Taken'
    $extra = Read-NumberInput -Prompt 'Days taken' -Default 1 -Minimum 0.01
    $newTaken = $Config.LeaveTaken + $extra

    Write-Host ("   Total taken: {0} Days -> {1} Days" -f (Format-LeaveNumber $Config.LeaveTaken), (Format-LeaveNumber $newTaken)) -ForegroundColor White

    $confirm = Read-YesNoInput -Prompt 'Save this?' -Default $true
    if (-not $confirm) {
        Write-Host '   Cancelled - no changes made.' -ForegroundColor Yellow
        return $Config
    }

    $Config.LeaveTaken = $newTaken
    $savedTo = Save-LeaveConfig -Config $Config -Path $SavePath
    $Config.Source = $savedTo
    Write-Host ("   {0} Saved to {1}" -f $script:Glyph.Check, $savedTo) -ForegroundColor Green

    $balance = Get-LeaveBalance -Config $Config -AsOf $Today -LeaveTaken $Config.LeaveTaken
    Show-Balance -Balance $balance

    return $Config
}

function Invoke-InteractiveMode {
    <# Main menu loop. Runs until the user quits. #>
    param([string]$ConfigFilePath)

    if (Test-LeaveConfigExists -Path $ConfigFilePath) {
        $config = Get-LeaveConfig -Path $ConfigFilePath
    }
    else {
        $config = Invoke-FirstRunSetup -SavePath $ConfigFilePath
    }

    while ($true) {
        Show-MenuScreen -Config $config
        $choice = (Read-Host ' Select an option').Trim().ToUpper()
        $today  = (Get-Date).Date

        switch ($choice) {
            '1' {
                $balance = Get-LeaveBalance -Config $config -AsOf $today -LeaveTaken $config.LeaveTaken
                Show-Balance -Balance $balance
                Wait-Continue
            }
            '2' {
                Write-Section 'Balance on a Specific Date'
                $asOf    = Read-DateInput -Prompt 'Date' -Default $today -Minimum $config.StartDate
                $balance = Get-LeaveBalance -Config $config -AsOf $asOf -LeaveTaken $config.LeaveTaken
                Show-Balance -Balance $balance
                Wait-Continue
            }
            '3' {
                $milestones = @(Get-LeaveMilestone -Config $config -AsOf $today)
                Show-Milestones -Milestones $milestones -AsOf $today
                Wait-Continue
            }
            '4' {
                $projection = @(Get-MonthlyProjection -Config $config -From $today -LeaveTaken $config.LeaveTaken)
                Show-Projection -Rows $projection
                Wait-Continue
            }
            '5' {
                Write-Section 'Simulate Taking Leave'
                $extra = Read-NumberInput -Prompt 'Additional days to take' -Default 1 -Minimum 0
                $asOf  = Read-DateInput   -Prompt 'Balance on date' -Default $today -Minimum $config.StartDate
                $balance = Get-LeaveBalance -Config $config -AsOf $asOf -LeaveTaken ($config.LeaveTaken + $extra)
                Show-Balance -Balance $balance -Simulated $extra
                Wait-Continue
            }
            '6' {
                Show-FullReport -Config $config -AsOf $today -LeaveTaken $config.LeaveTaken
                Wait-Continue
            }
            '7' {
                $config = Invoke-ConfigEditor -Config $config -SavePath $ConfigFilePath
                Wait-Continue
            }
            '8' {
                $config = Invoke-RecordLeaveTaken -Config $config -SavePath $ConfigFilePath -Today $today
                Wait-Continue
            }
            'Q' {
                Write-Host ''
                Write-Host (" {0} Goodbye." -f $script:Glyph.Check) -ForegroundColor Green
                Write-Host ''
                return
            }
            '0' { return }
            '' {
                # Empty input: exit rather than loop forever if input is
                # exhausted (e.g. piped stdin); in a console just redraw.
                if ([Console]::IsInputRedirected) { return }
            }
            default {
                Write-Host "   Unknown option '$choice'." -ForegroundColor Red
                Wait-Continue
            }
        }
    }
}

# ---------------------------------------------------------------------------
# Main
# ---------------------------------------------------------------------------
function Invoke-LeaveCLI {
    <# Direct (non-interactive) report, used when parameters are passed. #>
    param([datetime]$AsOf, [hashtable]$Bound)

    $config = Get-LeaveConfig -Path $ConfigPath

    if ($AsOf.Date -lt $config.StartDate.Date) {
        throw ("Calculation date {0} is before the employment start date {1}." -f (Format-LeaveDate $AsOf), (Format-LeaveDate $config.StartDate))
    }

    $effectiveTaken = $config.LeaveTaken
    if ($Bound.ContainsKey('Taken')) { $effectiveTaken = $Taken }
    $effectiveTaken += $SimulateTake

    Show-Banner
    Show-FullReport -Config $config -AsOf $AsOf -LeaveTaken $effectiveTaken -Simulated $SimulateTake
}

# Any report-shaping parameter (or -NoMenu) selects the direct report;
# otherwise start the interactive menu.
$directMode = $NoMenu -or
              $PSBoundParameters.ContainsKey('Date') -or
              $PSBoundParameters.ContainsKey('Taken') -or
              $PSBoundParameters.ContainsKey('SimulateTake')

if ($directMode) {
    $asOfDate = (Get-Date).Date
    if ($PSBoundParameters.ContainsKey('Date')) {
        $parsedDate = [datetime]::MinValue
        if (-not (ConvertTo-LeaveDate -Text $Date -Result ([ref]$parsedDate))) {
            throw ("Invalid -Date value '{0}'. Expected format {1}, e.g. 13-07-26." -f $Date, $script:DateFormat)
        }
        $asOfDate = $parsedDate
    }
    Invoke-LeaveCLI -AsOf $asOfDate -Bound $PSBoundParameters
}
else {
    Invoke-InteractiveMode -ConfigFilePath $ConfigPath
}
