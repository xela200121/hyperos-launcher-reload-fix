#Requires -Version 7.2
[CmdletBinding(DefaultParameterSetName = 'Apply')]
param(
    [Parameter(ParameterSetName = 'Apply')]
    [ValidatePattern('\A[A-Za-z][A-Za-z0-9_]*(\.[A-Za-z][A-Za-z0-9_]*)+\z')]
    [string]$Package = 'com.teslacoilsw.launcher',

    [Parameter(Mandatory, ParameterSetName = 'Restore')]
    [switch]$Restore
)

$ErrorActionPreference = 'Stop'
$OutputEncoding = [System.Text.UTF8Encoding]::new($false)
$previousConsoleEncoding = [Console]::OutputEncoding

function Invoke-Adb {
    param([string[]]$Arguments, [string]$InputText)

    if ($PSBoundParameters.ContainsKey('InputText')) {
        $output = $InputText | & $adb @Arguments
    } else {
        $output = & $adb @Arguments
    }
    if ($LASTEXITCODE -ne 0) {
        throw "ADB command failed (exit code $LASTEXITCODE). Check the device connection and the ADB error above."
    }
    return ($output -join "`n")
}

function Convert-LockedApps {
    param([string]$Value)

    if ([string]::IsNullOrWhiteSpace($Value) -or $Value.Trim() -ceq 'null') {
        return ,([System.Text.Json.Nodes.JsonArray]::new())
    }
    try {
        $users = [System.Text.Json.Nodes.JsonNode]::Parse($Value)
        if ($users -isnot [System.Text.Json.Nodes.JsonArray]) {
            throw 'Expected an array of users.'
        }
        foreach ($user in $users) {
            if ($user -isnot [System.Text.Json.Nodes.JsonObject] -or
                $null -eq $user['u'] -or $user['u'].ToJsonString() -cnotmatch '^\d+$' -or
                $user['pkgs'] -isnot [System.Text.Json.Nodes.JsonArray]) {
                throw 'Expected each user to have a numeric u and a pkgs array.'
            }
            foreach ($entry in $user['pkgs']) {
                if ($null -eq $entry -or !$entry.ToJsonString().StartsWith('"')) {
                    throw 'Expected package names to be strings.'
                }
            }
        }
        return ,$users
    } catch {
        throw 'Invalid locked_apps JSON or unexpected format. No changes were made.'
    }
}

try {
    [Console]::OutputEncoding = $OutputEncoding
    $adb = (Get-Command adb -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1).Source
    if (!$adb) { throw 'ADB was not found. Install Android Platform Tools and add their folder to PATH.' }

    $devices = @((Invoke-Adb -Arguments @('devices')) -split "\r?\n" |
        Where-Object { $_ -match '^\S+\s+\S+' -and $_ -notmatch '^List of devices attached\s*$' })
    if ($devices.Count -ne 1) {
        throw 'Connect exactly one Android device and disconnect other devices or emulators.'
    }
    $serial, $state = $devices[0].Trim() -split '\s+', 2
    if ($state -ne 'device') {
        throw "Device state is '$state'. Unlock the device and accept the USB debugging prompt."
    }

    $target = @('-s', $serial)
    $backupId = [Convert]::ToHexString([System.Text.Encoding]::UTF8.GetBytes($serial))
    $backup = Join-Path $PSScriptRoot "locked_apps-$backupId.backup"
    $get = $target + @('shell', 'settings', 'get', 'system', 'locked_apps')

    if ($Restore) {
        if (![IO.File]::Exists($backup)) {
            throw 'No original backup was found for this device next to fix.ps1.'
        }
        $updated = [IO.File]::ReadAllText($backup)
        $null = Convert-LockedApps $updated
    } else {
        $installed = Invoke-Adb -Arguments ($target + @('shell', 'cmd', 'package', 'list', 'packages', '--user', '0', $Package))
        if (($installed -split "\r?\n") -cnotcontains "package:$Package") {
            throw "Package '$Package' is not installed for Android user 0."
        }

        $original = Invoke-Adb -Arguments $get
        $users = Convert-LockedApps $original
        $primary = @($users | Where-Object { $_['u'].ToJsonString() -ceq '0' })
        if ($primary.Count -gt 1) { throw 'Invalid locked_apps configuration. Multiple entries exist for user 0.' }
        if ($primary.Count -eq 0) {
            $users.Add([System.Text.Json.Nodes.JsonNode]::Parse('{"u":0,"pkgs":[]}'))
            $packages = $users[$users.Count - 1]['pkgs']
        } else {
            $packages = $primary[0]['pkgs']
        }

        $packageJson = ConvertTo-Json -InputObject $Package -Compress
        $alreadyLocked = $false
        foreach ($entry in $packages) {
            # Decode escaped characters before comparing package names.
            if (($entry.ToJsonString() | ConvertFrom-Json) -ceq $Package) {
                $alreadyLocked = $true
                break
            }
        }
        if ($alreadyLocked) {
            Write-Host "$Package is already locked for Android user 0."
            $updated = $original
        } else {
            $packages.Add([System.Text.Json.Nodes.JsonNode]::Parse($packageJson))
            $updated = $users.ToJsonString()
            if (![IO.File]::Exists($backup)) {
                $temporary = "$backup.$([Guid]::NewGuid().ToString('N')).tmp"
                try {
                    [IO.File]::WriteAllText($temporary, $original)
                    [IO.File]::Move($temporary, $backup)
                } catch {
                    throw "Could not save the original backup. No changes were made. $($_.Exception.Message)"
                } finally {
                    [IO.File]::Delete($temporary)
                }
            }
            Write-Host "Original backup: $backup"
        }
    }

    $current = Invoke-Adb -Arguments $get
    if ($Restore) {
        $null = Convert-LockedApps $current
    }
    if (!$Restore -and $current -cne $original) {
        throw 'locked_apps changed while preparing the update. Run the script again.'
    }
    $expected = $updated
    if ($updated.Trim() -ceq 'null') {
        $command = 'settings delete system locked_apps'
        $expected = 'null'
    } else {
        # Send JSON over stdin to bypass Windows native argument quoting.
        # POSIX single-quote escaping keeps the entire JSON in one shell argument.
        $quote = "'"
        $escaped = $updated.Replace($quote, $quote + '"' + $quote + '"' + $quote)
        $command = "settings put system locked_apps '$escaped'"
    }
    if ($current -cne $expected) {
        $null = Invoke-Adb -Arguments ($target + @('shell', '-T', 'sh')) -InputText ($command + '; exit $?' + "`n")
        if ((Invoke-Adb -Arguments $get) -cne $expected) {
            throw 'Verification failed. The device did not return the expected locked_apps value.'
        }
    }
    Write-Host 'Verified locked_apps. Reboot the device for the change to take effect.'
    if ((Read-Host 'Reboot the device now? [y/N]') -match '^(y|yes)$') {
        $null = Invoke-Adb -Arguments ($target + @('reboot'))
    }
} catch {
    throw $_.Exception.Message
} finally {
    [Console]::OutputEncoding = $previousConsoleEncoding
}
