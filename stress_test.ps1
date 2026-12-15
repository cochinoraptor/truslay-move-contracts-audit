<#
.SYNOPSIS
    Testnet stress test for the Truslay agent_firewall package.

.DESCRIPTION
    Runs setup once (register agent, create policy, bind identity), then sends
    N calls to check_and_update_with_identity on the same policy. At the end it
    pauses the policy and checks that one more call aborts with EPolicyPaused (5).
    Results go to the screen and to stress_test_results.txt.

    Requirements: Sui CLI 1.85.x ("sui" on PATH), active address = Publisher,
    active network = testnet. No npm or Node.js is needed.

.EXAMPLE
    powershell -ExecutionPolicy Bypass -File .\stress_test.ps1
    powershell -ExecutionPolicy Bypass -File .\stress_test.ps1 -Count 1000
#>
param(
    [int]$Count = 100,
    [string]$Sui = 'sui'
)

# ============================================================================
# CONFIG - real Testnet deployment (Dec 15, 2026, epoch 1314)
# These IDs are valid ONLY on Testnet. Do NOT reuse them on Mainnet.
# ============================================================================
$Config = [ordered]@{
    PackageId            = '0xa199ecd00bba9286d9d5d0d63c75e161e8834c22a868a71439f9051257f2a60e'
    PolicyAdminCap       = '0x1b01f952526a503407feb609faf4e023833346cfb333fe8bf81db62e83753eec'
    IdentityAdminCap     = '0x925d82f9a8647c33ed0770b09171e28be086f0af73d46b78a08c3be1e85ee2c1'
    RegistryId           = '0xa47e18254f3b5ec6a03a64fa1694ac51a02dfe706f3fb56ab3b0f83de855fe80'
    MockUsdcType         = '0xa199ecd00bba9286d9d5d0d63c75e161e8834c22a868a71439f9051257f2a60e::mock_usdc::MOCK_USDC'
    Publisher            = '0x6faab1a1e567ccd7af8e2e2b28fe27c6fc0ba177b92904e639ca2511f1f103b6'
    Agent                = '0x6faab1a1e567ccd7af8e2e2b28fe27c6fc0ba177b92904e639ca2511f1f103b6'
    Recipient            = '0x6faab1a1e567ccd7af8e2e2b28fe27c6fc0ba177b92904e639ca2511f1f103b6'
    ClockId              = '0x6'
    MetadataUri          = 'truslay://test'
    MaxPerTx             = 1
    MaxDaily             = 1000
    WhitelistRequired    = $false
    AmountPerCall        = 1
    GasBudget            = 50000000
    MinGasSui            = 0.05
    EPolicyPausedCode    = 5
}

$script:SuiExe = $Sui
$script:StatePath = Join-Path $PSScriptRoot 'stress_test_state.json'
$script:ResultsPath = Join-Path $PSScriptRoot 'stress_test_results.txt'

try { [Console]::OutputEncoding = [System.Text.Encoding]::UTF8 } catch { }
$ErrorActionPreference = 'Continue'

# ============================================================================
# Helpers
# ============================================================================

function Invoke-SuiCall {
    param([string[]]$CallArgs)

    $errFile = [System.IO.Path]::GetTempFileName()
    $sw = [System.Diagnostics.Stopwatch]::StartNew()
    $stdout = & $script:SuiExe @CallArgs 2>$errFile | Out-String
    $exitCode = $LASTEXITCODE
    $sw.Stop()

    $stderr = ''
    if (Test-Path $errFile) {
        $stderr = Get-Content -Raw -Path $errFile -ErrorAction SilentlyContinue
        Remove-Item -Path $errFile -Force -ErrorAction SilentlyContinue
    }

    $tx = $null
    if ($stdout -and $stdout.Trim()) {
        try { $tx = $stdout | ConvertFrom-Json } catch { $tx = $null }
    }

    $errorText = ''
    if ($null -ne $tx -and ($tx.PSObject.Properties.Name -contains 'effects') -and $tx.effects -and $tx.effects.status) {
        if ([string]$tx.effects.status.status -ne 'success') {
            $errorText = [string]$tx.effects.status.error
        }
    }
    if (-not $errorText) {
        $errorText = (($stdout + "`n" + $stderr).Trim())
    }

    $success = ($exitCode -eq 0)
    if ($null -ne $tx -and ($tx.PSObject.Properties.Name -contains 'effects') -and $tx.effects -and $tx.effects.status) {
        if ([string]$tx.effects.status.status -ne 'success') { $success = $false }
    }
    if ($exitCode -eq 0 -and $stdout -notmatch '"status"\s*:\s*"success"' -and $stdout -match 'MoveAbort') {
        $success = $false
    }

    return [pscustomobject]@{
        Success    = $success
        ExitCode   = $exitCode
        ElapsedMs  = [double]$sw.Elapsed.TotalMilliseconds
        Tx         = $tx
        Stdout     = $stdout
        Stderr     = $stderr
        ErrorText  = $errorText
    }
}

function Get-AbortCode {
    param([string]$Text)
    if (-not $Text) { return -1 }
    $m = [regex]::Match($Text, 'MoveAbort[\s\S]*?,\s*(\d+)\)\s*in command')
    if ($m.Success) { return [int]$m.Groups[1].Value }
    $m = [regex]::Match($Text, 'MoveAbort[\s\S]*?code:\s*(\d+)')
    if ($m.Success) { return [int]$m.Groups[1].Value }
    $m = [regex]::Match($Text, 'abort code[:\s]+(\d+)')
    if ($m.Success) { return [int]$m.Groups[1].Value }
    $m = [regex]::Match($Text, 'with code\s+(\d+)')
    if ($m.Success) { return [int]$m.Groups[1].Value }
    return -1
}

function Get-CreatedObjectId {
    param($Tx, [string]$TypePattern)
    if ($null -eq $Tx) { return $null }
    if (-not ($Tx.PSObject.Properties.Name -contains 'objectChanges') -or $null -eq $Tx.objectChanges) { return $null }
    foreach ($ch in @($Tx.objectChanges)) {
        if ([string]$ch.type -eq 'created' -and ([string]$ch.objectType -match $TypePattern)) {
            return [string]$ch.objectId
        }
    }
    return $null
}

function Get-SuiBalanceMist {
    $raw = & $script:SuiExe client balance --json 2>$null | Out-String
    if (-not $raw -or -not $raw.Trim()) { return $null }
    try { $data = $raw | ConvertFrom-Json } catch { return $null }

    $queue = New-Object System.Collections.Queue
    $queue.Enqueue($data)
    while ($queue.Count -gt 0) {
        $node = $queue.Dequeue()
        if ($null -eq $node) { continue }
        if ($node -is [string] -or $node -is [System.ValueType]) { continue }
        if ($node -is [System.Collections.IEnumerable] -and -not ($node -is [System.Management.Automation.PSCustomObject])) {
            foreach ($x in $node) { $queue.Enqueue($x) }
            continue
        }
        $names = @($node.PSObject.Properties | ForEach-Object { $_.Name })
        if (($names -contains 'coinType') -and ($names -contains 'balance') -and ([string]$node.coinType -like '*::sui::SUI')) {
            return [decimal]$node.balance
        }
        foreach ($p in $node.PSObject.Properties) {
            if ($null -ne $p.Value -and ($p.Value -is [System.Collections.IEnumerable] -or $p.Value -is [System.Management.Automation.PSCustomObject])) {
                $queue.Enqueue($p.Value)
            }
        }
    }
    return $null
}

function Get-Median {
    param([double[]]$Values)
    if ($null -eq $Values -or $Values.Count -eq 0) { return 0.0 }
    $sorted = @($Values | Sort-Object)
    $n = $sorted.Count
    if ($n % 2 -eq 1) { return [double]$sorted[[int](($n - 1) / 2)] }
    return ([double]$sorted[$n / 2 - 1] + [double]$sorted[$n / 2]) / 2.0
}

function Write-Log {
    param([string]$Line, [string]$Color = 'Gray')
    Write-Host $Line -ForegroundColor $Color
    $script:ReportLines.Add($Line) | Out-Null
}

# ============================================================================
# Main
# ============================================================================

$script:ReportLines = New-Object System.Collections.Generic.List[string]

Write-Host ""
Write-Host "=== Truslay agent_firewall - Testnet stress test ===" -ForegroundColor Cyan
Write-Host "Package: $($Config.PackageId)"
Write-Host "Calls requested: $Count"
Write-Host ""

$cmd = Get-Command $script:SuiExe -ErrorAction SilentlyContinue
if ($null -eq $cmd) {
    Write-Host "ERROR: Sui CLI not found ('$($script:SuiExe)'). Install it or add it to PATH." -ForegroundColor Red
    exit 1
}

# --- Pre-check: active address must be the Publisher (ctx.sender() == policy.agent) ---
$active = (& $script:SuiExe client active-address 2>$null | Out-String).Trim()
if ($active -ne $Config.Publisher) {
    Write-Host "ERROR: active address is $active" -ForegroundColor Red
    Write-Host "This script must run as Publisher: $($Config.Publisher)" -ForegroundColor Red
    Write-Host "Run: sui client switch --address $($Config.Publisher)" -ForegroundColor Yellow
    exit 1
}

$gasArgs = @('--gas-budget', [string]$Config.GasBudget, '--json')

# --- A1. register_agent (permissionless) ---
Write-Host "[Setup 1/3] register_agent ..."
$identityId = $null
$r = Invoke-SuiCall -CallArgs (@('client', 'call', '--package', $Config.PackageId, '--module', 'agent_identity', '--function', 'register_agent') +
    @('--args', $Config.RegistryId, $Config.Agent, $Config.MetadataUri, $Config.ClockId) + $gasArgs)
if ($r.Success) {
    $identityId = Get-CreatedObjectId -Tx $r.Tx -TypePattern '::agent_identity::AgentIdentity'
    if ($identityId) {
        Write-Host "  AgentIdentity created: $identityId" -ForegroundColor Green
    } else {
        Write-Host "  WARNING: tx succeeded but no AgentIdentity was found in objectChanges." -ForegroundColor Yellow
    }
} else {
    Write-Host "  register_agent failed (may already be registered). Continuing." -ForegroundColor Yellow
    Write-Host "  Detail: $($r.ErrorText)" -ForegroundColor DarkYellow
}

if (-not $identityId) {
    if (Test-Path $script:StatePath) {
        try {
            $state = Get-Content -Raw -Path $script:StatePath | ConvertFrom-Json
            if ($state.IdentityId) {
                $identityId = [string]$state.IdentityId
                Write-Host "  Using saved AgentIdentity: $identityId" -ForegroundColor Yellow
            }
        } catch { }
    }
}
if (-not $identityId) {
    Write-Host "ERROR: could not get an AgentIdentity id. Fix register_agent and run again." -ForegroundColor Red
    exit 1
}

# --- A2. create_policy<MOCK_USDC> (max_per_tx=1, max_daily=1000, whitelist=false) ---
Write-Host "[Setup 2/3] create_policy ..."
$r = Invoke-SuiCall -CallArgs (@('client', 'call', '--package', $Config.PackageId, '--module', 'spending_policy', '--function', 'create_policy') +
    @('--type-args', $Config.MockUsdcType) +
    @('--args', $Config.PolicyAdminCap, $Config.Agent, [string]$Config.MaxPerTx, [string]$Config.MaxDaily, 'false', $Config.ClockId) + $gasArgs)
if (-not $r.Success) {
    Write-Host "ERROR: create_policy failed: $($r.ErrorText)" -ForegroundColor Red
    exit 1
}
$policyId = Get-CreatedObjectId -Tx $r.Tx -TypePattern '::spending_policy::SpendingPolicy'
if (-not $policyId) {
    Write-Host "ERROR: create_policy succeeded but no SpendingPolicy was found in objectChanges." -ForegroundColor Red
    exit 1
}
Write-Host "  SpendingPolicy created: $policyId" -ForegroundColor Green

# --- A3. bind_identity<MOCK_USDC> (real signature: spending_policy AdminCap, policy, identity; no clock) ---
Write-Host "[Setup 3/3] bind_identity ..."
$r = Invoke-SuiCall -CallArgs (@('client', 'call', '--package', $Config.PackageId, '--module', 'spending_policy', '--function', 'bind_identity') +
    @('--type-args', $Config.MockUsdcType) +
    @('--args', $Config.PolicyAdminCap, $policyId, $identityId) + $gasArgs)
if (-not $r.Success) {
    Write-Host "ERROR: bind_identity failed: $($r.ErrorText)" -ForegroundColor Red
    exit 1
}
Write-Host "  Identity bound to policy." -ForegroundColor Green

# Save ids so a second run can reuse the identity if register_agent fails.
try {
    [pscustomobject]@{
        IdentityId = $identityId
        PolicyId   = $policyId
        UpdatedAt  = (Get-Date).ToString('s')
    } | ConvertTo-Json | Set-Content -Path $script:StatePath -Encoding UTF8
} catch { }

Write-Host ""
Write-Host "Setup complete. Policy: $policyId | Identity: $identityId" -ForegroundColor Cyan
Write-Host ""

# --- B. Main loop ---
$latencies = New-Object System.Collections.Generic.List[double]
$accepted = 0
$aborted = 0
$outOfGas = $false

for ($i = 1; $i -le $Count; $i++) {
    # Gas check before each call.
    $balMist = Get-SuiBalanceMist
    if ($null -ne $balMist) {
        $balSui = [double]$balMist / 1000000000.0
        if ($balSui -lt $Config.MinGasSui) {
            Write-Host "OUT OF GAS — run: sui client faucet" -ForegroundColor Red
            Write-Host "  SUI balance: $balSui" -ForegroundColor Red
            $outOfGas = $true
            break
        }
    }

    $r = Invoke-SuiCall -CallArgs (@('client', 'call', '--package', $Config.PackageId, '--module', 'spending_policy', '--function', 'check_and_update_with_identity') +
        @('--type-args', $Config.MockUsdcType) +
        @('--args', $policyId, $identityId, [string]$Config.AmountPerCall, $Config.Recipient, $Config.ClockId) + $gasArgs)

    $latencies.Add($r.ElapsedMs) | Out-Null
    if ($r.Success) {
        $accepted++
    } else {
        $aborted++
        $code = Get-AbortCode -Text $r.ErrorText
        Write-Host "  [#$i] ABORT code=$code" -ForegroundColor Yellow
    }

    if (($i % 10 -eq 0) -or ($i -eq $Count)) {
        $sent = $accepted + $aborted
        Write-Host ("[{0}/{1}] sent={2} accepted={3} aborted={4} last={5:N0} ms" -f $i, $Count, $sent, $accepted, $aborted, $r.ElapsedMs)
    }
}

# --- C. Kill-switch check ---
$killResult = 'NOT RUN (stopped before loop end)'
if (-not $outOfGas) {
    Write-Host ""
    Write-Host "[Kill-switch] pause_policy ..."
    $p = Invoke-SuiCall -CallArgs (@('client', 'call', '--package', $Config.PackageId, '--module', 'spending_policy', '--function', 'pause_policy') +
        @('--type-args', $Config.MockUsdcType) +
        @('--args', $Config.PolicyAdminCap, $policyId) + $gasArgs)
    if (-not $p.Success) {
        $killResult = "FAIL (pause_policy failed: $($p.ErrorText))"
        Write-Host "  pause_policy failed: $($p.ErrorText)" -ForegroundColor Red
    } else {
        Write-Host "  Policy paused. Sending one more check_and_update_with_identity ..."
        $k = Invoke-SuiCall -CallArgs (@('client', 'call', '--package', $Config.PackageId, '--module', 'spending_policy', '--function', 'check_and_update_with_identity') +
            @('--type-args', $Config.MockUsdcType) +
            @('--args', $policyId, $identityId, [string]$Config.AmountPerCall, $Config.Recipient, $Config.ClockId) + $gasArgs)
        $kcode = Get-AbortCode -Text $k.ErrorText
        if ((-not $k.Success) -and ($kcode -eq $Config.EPolicyPausedCode)) {
            $killResult = 'PASS (aborted with EPolicyPaused = 5)'
            Write-Host "  PASS: call aborted with EPolicyPaused (5)." -ForegroundColor Green
        } elseif ($k.Success) {
            $killResult = 'FAIL (paused policy accepted the call)'
            Write-Host "  FAIL: paused policy accepted the call." -ForegroundColor Red
        } else {
            $killResult = "FAIL (expected abort code 5, got $kcode)"
            Write-Host "  FAIL: expected abort code 5, got $kcode" -ForegroundColor Red
            Write-Host "  Detail: $($k.ErrorText)" -ForegroundColor DarkYellow
        }
    }
} else {
    Write-Host ""
    Write-Host "[Kill-switch] skipped: out of gas." -ForegroundColor Yellow
}

# --- D. Final report ---
$sent = $accepted + $aborted
$min = 0.0; $med = 0.0; $max = 0.0
if ($latencies.Count -gt 0) {
    $arr = $latencies.ToArray()
    $min = [double](@($arr | Measure-Object -Minimum).Minimum)
    $max = [double](@($arr | Measure-Object -Maximum).Maximum)
    $med = Get-Median -Values $arr
}

Write-Host ""
Write-Host "=== FINAL REPORT ===" -ForegroundColor Cyan
Write-Log "=== Truslay agent_firewall - Testnet stress test report ==="
Write-Log ("Date:                " + (Get-Date).ToString('yyyy-MM-dd HH:mm:ss'))
Write-Log ("Network:             testnet")
Write-Log ("Package ID:          " + $Config.PackageId)
Write-Log ("SpendingPolicy ID:   " + $policyId)
Write-Log ("AgentIdentity ID:    " + $identityId)
Write-Log ("Calls requested:     " + $Count)
Write-Log ("Total sent:          " + $sent)
Write-Log ("Accepted:            " + $accepted)
Write-Log ("Aborted:             " + $aborted)
Write-Log ("Stopped out of gas:  " + $outOfGas)
Write-Log ("Latency min (ms):    " + ("{0:N1}" -f $min))
Write-Log ("Latency median (ms): " + ("{0:N1}" -f $med))
Write-Log ("Latency max (ms):    " + ("{0:N1}" -f $max))
Write-Log ("Kill-switch:         " + $killResult)
Write-Log ("Note: latency is measured around each 'sui client call' (submit + wait for finality).")

try {
    $script:ReportLines | Set-Content -Path $script:ResultsPath -Encoding UTF8
    Write-Host ""
    Write-Host "Report saved to: $($script:ResultsPath)" -ForegroundColor Green
} catch {
    Write-Host "WARNING: could not write $($script:ResultsPath): $_" -ForegroundColor Yellow
}
