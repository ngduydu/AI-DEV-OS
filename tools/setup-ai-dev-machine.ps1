param(
    [switch]$SkipMcp,
    [switch]$WithSqlServerMcp,
    [switch]$SkipSqlServerMcp,
    [switch]$SkipExternalAiStack,
    [switch]$SelfTest
)

$ErrorActionPreference = "Stop"

if ($env:OS -ne "Windows_NT") {
    throw "Script này hiện chỉ hỗ trợ Windows."
}

$RepoRoot = (Resolve-Path (Join-Path $PSScriptRoot "..")).Path
$Results = New-Object System.Collections.Generic.List[object]

# Pin third-party installer source to an immutable reviewed commit.
# The upstream installer then performs mandatory SHA-256 verification for the release binary.
$CodebaseMemoryInstallerCommit = "a5b248f47272413189746589b9a2c551c6b6c5ec"
$CodebaseMemoryVersion = "v0.12.1"
$CodebaseMemoryInstallerUrl = "https://raw.githubusercontent.com/DeusData/codebase-memory-mcp/$CodebaseMemoryInstallerCommit/install.ps1"
$CodebaseMemoryReleaseUrl = "https://github.com/DeusData/codebase-memory-mcp/releases/download/$CodebaseMemoryVersion"

function Add-Result {
    param([string]$Name, [string]$Status, [string]$Detail)
    $Results.Add([PSCustomObject]@{ Name = $Name; Status = $Status; Detail = $Detail }) | Out-Null
}

function Test-Command {
    param([string]$Name)
    return $null -ne (Get-Command $Name -ErrorAction SilentlyContinue)
}

function Refresh-ProcessPath {
    $machine = [Environment]::GetEnvironmentVariable("Path", "Machine")
    $user = [Environment]::GetEnvironmentVariable("Path", "User")
    $extra = @(
        (Join-Path $env:LOCALAPPDATA "Microsoft\WinGet\Links"),
        (Join-Path $env:LOCALAPPDATA "Programs\codebase-memory-mcp"),
        (Join-Path $env:APPDATA "npm"),
        (Join-Path $HOME ".dotnet\tools"),
        (Join-Path $HOME ".local\bin")
    ) | Where-Object { $_ -and (Test-Path $_) }

    $env:Path = (($machine, $user) + $extra | Where-Object { $_ } | Select-Object -Unique) -join ";"
}

function Ensure-UserPathEntry {
    param([string]$Path)

    if (-not $Path -or -not (Test-Path $Path)) { return }

    $userPath = [Environment]::GetEnvironmentVariable("Path", "User")
    $parts = @($userPath -split ';' | Where-Object { $_ })
    $exists = $false
    foreach ($part in $parts) {
        if ([string]::Equals($part.TrimEnd('\'), $Path.TrimEnd('\'), [System.StringComparison]::OrdinalIgnoreCase)) {
            $exists = $true
            break
        }
    }

    if (-not $exists) {
        $newUserPath = (($parts + $Path) | Select-Object -Unique) -join ';'
        [Environment]::SetEnvironmentVariable("Path", $newUserPath, "User")
    }

    Refresh-ProcessPath
}

function Ensure-Winget {
    if (Test-Command "winget") {
        Add-Result "winget" "PASS" "Đã có."
        return
    }
    Add-Result "winget" "BLOCKED" "Không tìm thấy winget. Cài App Installer của Microsoft rồi chạy lại script."
}

function Ensure-WingetPackage {
    param([string]$DisplayName, [string]$CommandName, [string]$PackageId)

    if (Test-Command $CommandName) {
        try {
            $version = (& $CommandName --version 2>&1 | Select-Object -First 1)
            Add-Result $DisplayName "PASS" "Đã có: $version"
        } catch {
            Add-Result $DisplayName "PASS" "Đã có command '$CommandName'."
        }
        return
    }

    if (-not (Test-Command "winget")) {
        Add-Result $DisplayName "BLOCKED" "Thiếu winget nên chưa thể cài $PackageId."
        return
    }

    Write-Host "Đang cài $DisplayName..." -ForegroundColor Cyan
    & winget install --id $PackageId -e --accept-source-agreements --accept-package-agreements --silent
    if ($LASTEXITCODE -ne 0) {
        Add-Result $DisplayName "FAIL" "winget install thất bại với mã $LASTEXITCODE."
        return
    }

    Refresh-ProcessPath
    if (Test-Command $CommandName) {
        try {
            $version = (& $CommandName --version 2>&1 | Select-Object -First 1)
            Add-Result $DisplayName "PASS" "Đã cài: $version"
        } catch {
            Add-Result $DisplayName "PASS" "Đã cài command '$CommandName'."
        }
    } else {
        Add-Result $DisplayName "BLOCKED" "Đã cài nhưng terminal hiện tại chưa thấy '$CommandName'. Mở terminal mới rồi chạy lại."
    }
}

function Ensure-Repomix {
    if (Test-Command "repomix") {
        try {
            $version = (& repomix --version 2>&1 | Select-Object -First 1)
            Add-Result "Repomix" "PASS" "Đã có: $version"
        } catch {
            Add-Result "Repomix" "PASS" "Đã có command repomix."
        }
        return
    }

    if (-not (Test-Command "npm")) {
        Add-Result "Repomix" "BLOCKED" "Thiếu npm/Node.js. Repomix hiện yêu cầu Node.js >= 22. Cài Node phù hợp môi trường team rồi chạy lại."
        return
    }

    try {
        $nodeVersionText = (& node --version 2>&1 | Select-Object -First 1)
        $nodeMajor = [int](($nodeVersionText -replace '^v','').Split('.')[0])
        if ($nodeMajor -lt 22) {
            Add-Result "Repomix" "BLOCKED" "Node hiện tại là $nodeVersionText; Repomix yêu cầu Node.js >= 22. Không tự nâng Node để tránh ảnh hưởng project khác."
            return
        }
    } catch {
        Add-Result "Repomix" "BLOCKED" "Không xác định được Node version."
        return
    }

    Write-Host "Đang cài Repomix..." -ForegroundColor Cyan
    & npm install -g repomix@latest
    if ($LASTEXITCODE -ne 0) {
        Add-Result "Repomix" "FAIL" "npm install -g repomix@1.18.0 thất bại với mã $LASTEXITCODE."
        return
    }

    Refresh-ProcessPath
    if (Test-Command "repomix") {
        $version = (& repomix --version 2>&1 | Select-Object -First 1)
        Add-Result "Repomix" "PASS" "Đã cài: $version"
    } else {
        Add-Result "Repomix" "BLOCKED" "Đã cài nhưng terminal hiện tại chưa thấy repomix. Mở terminal mới rồi chạy lại."
    }
}

function Resolve-CbmExecutable {
    # Luôn ưu tiên binary thật. Không lấy shim .cmd do chính AI-DEV-OS tạo,
    # nếu không shim có thể tự trỏ vào chính nó và lặp vô hạn.
    $defaultPath = Join-Path $env:LOCALAPPDATA "Programs\codebase-memory-mcp\codebase-memory-mcp.exe"
    if (Test-Path $defaultPath) { return $defaultPath }

    $command = Get-Command "codebase-memory-mcp" -ErrorAction SilentlyContinue
    if ($command -and $command.Source -and ([System.IO.Path]::GetExtension($command.Source) -ieq ".exe")) {
        return $command.Source
    }

    return $null
}

function Ensure-CodebaseMemoryShim {
    param([string]$Executable)

    if (-not $Executable -or -not (Test-Path $Executable)) { return }
    if ([System.IO.Path]::GetExtension($Executable) -ine ".exe") {
        throw "Không tạo shim codebase-memory-mcp từ non-exe path: $Executable"
    }

    $binDir = Join-Path $HOME ".local\bin"
    New-Item -ItemType Directory -Path $binDir -Force | Out-Null
    Ensure-UserPathEntry -Path $binDir

    $shimPath = Join-Path $binDir "codebase-memory-mcp.cmd"
    if ([System.IO.Path]::GetFullPath($shimPath) -eq [System.IO.Path]::GetFullPath($Executable)) {
        throw "Shim codebase-memory-mcp không được trỏ vào chính nó."
    }

    if (Test-Path -LiteralPath $shimPath) {
        $existingShim = Get-Content -LiteralPath $shimPath -Raw
        if ($existingShim -match [regex]::Escape($Executable)) { return }
        Write-Host "Giữ nguyên shim codebase-memory-mcp đã tồn tại; không ghi đè." -ForegroundColor Yellow
        return
    }
    $shimContent = "@echo off`r`n`"$Executable`" %*`r`n"
    [System.IO.File]::WriteAllText($shimPath, $shimContent, [System.Text.Encoding]::ASCII)
}

function Ensure-CodebaseMemoryAutoIndex {
    param([string]$Executable)

    if (-not $Executable -or -not (Test-Path $Executable)) {
        Add-Result "Codebase Memory auto-index" "BLOCKED" "Không tìm thấy executable để cấu hình."
        return
    }

    $config = & $Executable config list 2>&1
    $configText = ($config | Out-String)
    $settingsChanged = $false

    # auto_index luôn tắt: bật thì mỗi session mới tự index lại repo; repo lớn (20k+ file)
    # hay bị ép index toàn bộ và chiếm gần hết CPU. Repo đã index vẫn được watcher cập nhật.
    if ($configText -notmatch '(?im)^\s*auto_index\s*[:=]\s*(false|0)\b') {
        & $Executable config set auto_index false 2>&1 | ForEach-Object { Write-Host $_ }
        if ($LASTEXITCODE -ne 0) {
            Add-Result "Codebase Memory auto-index" "FAIL" "Không tắt được auto_index"
            return
        }
        $settingsChanged = $true
    }

    # Watcher: chỉ đặt default cho key chưa tồn tại; giữ nguyên giá trị đã được cấu hình.
    $defaults = @(
        @{ Key = "auto_watch"; Value = "true" },
        @{ Key = "watcher_enabled"; Value = "true" }
    )
    foreach ($setting in $defaults) {
        $keyPattern = "(?im)^\s*" + [regex]::Escape($setting.Key) + "\s*[:=]"
        if ($configText -match $keyPattern) {
            Write-Host "Giữ nguyên Codebase Memory setting '$($setting.Key)'." -ForegroundColor DarkGray
            continue
        }
        $settingArgs = @("config", "set", $setting.Key, $setting.Value)
        & $Executable @settingArgs 2>&1 | ForEach-Object { Write-Host $_ }
        if ($LASTEXITCODE -ne 0) {
            Add-Result "Codebase Memory auto-index" "FAIL" "Không đặt được default: $($setting.Key)"
            return
        }
        $settingsChanged = $true
    }

    # Chỉ restart daemon khi script vừa bổ sung setting mặc định.
    if ($settingsChanged) {
        & $Executable daemon stop 2>&1 | ForEach-Object { Write-Host $_ }
    }

    $config = & $Executable config list 2>&1
    $configText = ($config | Out-String)
    if ($configText -match '(?im)^\s*auto_index\s*[:=]\s*(false|0)\b' -and
        $configText -match 'auto_watch[^\r\n]*(true|1)' -and
        $configText -match 'watcher_enabled[^\r\n]*(true|1)') {
        Add-Result "Codebase Memory auto-index" "PASS" "auto_index tắt; auto_watch + watcher_enabled bật: repo đã index tự cập nhật, repo mới index một lần bằng index_repository."
    } else {
        Add-Result "Codebase Memory auto-index" "BLOCKED" "Đã ghi cấu hình nhưng chưa xác minh được cả 3 setting."
    }
}

function Ensure-CodebaseMemory {
    $existing = Resolve-CbmExecutable
    if ($existing) {
        Ensure-UserPathEntry -Path (Split-Path -Parent $existing)
        Ensure-CodebaseMemoryShim -Executable $existing
        Ensure-CodebaseMemoryAutoIndex -Executable $existing
        try {
            $version = (& $existing --version 2>&1 | Select-Object -First 1)
            Add-Result "codebase-memory-mcp" "PASS" "Đã có: $version; giữ nguyên phiên bản và áp dụng profile auto-index theo cấu hình hiện có."
        } catch {
            Add-Result "codebase-memory-mcp" "PASS" "Đã có executable: $existing; giữ nguyên phiên bản và cấu hình hiện có."
        }
        return $existing
    }

    $tempDir = Join-Path ([System.IO.Path]::GetTempPath()) ("ai-dev-os-cbm-" + [guid]::NewGuid().ToString("N"))
    New-Item -ItemType Directory -Path $tempDir -Force | Out-Null
    $installer = Join-Path $tempDir "install.ps1"

    try {
        Write-Host "Đang tải installer chính thức của codebase-memory-mcp..." -ForegroundColor Cyan
        Invoke-WebRequest -UseBasicParsing -Uri $CodebaseMemoryInstallerUrl -OutFile $installer
        Unblock-File $installer -ErrorAction SilentlyContinue

        Write-Host "Đang cài codebase-memory-mcp $CodebaseMemoryVersion (binary only, không cho tool tự sửa agent config)..." -ForegroundColor Cyan
        $previousDownloadUrl = $env:CBM_DOWNLOAD_URL
        try {
            $env:CBM_DOWNLOAD_URL = $CodebaseMemoryReleaseUrl
            $installOutput = & powershell -NoProfile -ExecutionPolicy Bypass -File $installer --skip-config 2>&1
            $installExitCode = $LASTEXITCODE
        }
        finally {
            if ($null -eq $previousDownloadUrl) {
                Remove-Item Env:CBM_DOWNLOAD_URL -ErrorAction SilentlyContinue
            }
            else {
                $env:CBM_DOWNLOAD_URL = $previousDownloadUrl
            }
        }
        $installOutput | ForEach-Object { Write-Host $_ }

        if ($installExitCode -ne 0) {
            Add-Result "codebase-memory-mcp" "FAIL" "Installer thất bại với mã $installExitCode."
            return $null
        }

        Refresh-ProcessPath
        $installed = Resolve-CbmExecutable
        if (-not $installed) {
            Add-Result "codebase-memory-mcp" "BLOCKED" "Installer chạy xong nhưng chưa tìm thấy executable. Mở terminal mới rồi chạy lại."
            return $null
        }

        Ensure-UserPathEntry -Path (Split-Path -Parent $installed)
        Ensure-CodebaseMemoryShim -Executable $installed
        Ensure-CodebaseMemoryAutoIndex -Executable $installed
        $version = (& $installed --version 2>&1 | Select-Object -First 1)
        Add-Result "codebase-memory-mcp" "PASS" "Đã cài: $version; PATH + profile auto-index đã được kiểm tra."
        return $installed
    } catch {
        Add-Result "codebase-memory-mcp" "FAIL" $_.Exception.Message
        return $null
    } finally {
        Remove-Item -Recurse -Force $tempDir -ErrorAction SilentlyContinue
    }
}

function Ensure-ClaudeMcp {
    param([string]$CbmExe)

    if ($SkipMcp) {
        Add-Result "Claude MCP" "SKIP" "Đã bỏ qua theo tham số -SkipMcp."
        return
    }

    if (-not $CbmExe) {
        Add-Result "Claude MCP" "BLOCKED" "Chưa có codebase-memory-mcp executable."
        return
    }

    if (-not (Test-Command "claude")) {
        Add-Result "Claude MCP" "BLOCKED" "Không tìm thấy Claude Code CLI."
        return
    }

    # Đọc trước; entry đã có thì giữ nguyên, không remove/re-add.
    $getOutput = & claude mcp get codebase-memory-mcp 2>&1
    $getExitCode = $LASTEXITCODE
    $getText = ($getOutput | Out-String).Trim()
    if ($getExitCode -ne 0) {
        Write-Host "Chưa có codebase-memory-mcp; đang thêm entry mới..." -ForegroundColor Cyan
        $addOutput = & claude mcp add --transport stdio --scope user codebase-memory-mcp -- $CbmExe 2>&1
        $addExitCode = $LASTEXITCODE
        $addOutput | ForEach-Object { Write-Host $_ }
        if ($addExitCode -ne 0) {
            Add-Result "Claude MCP" "FAIL" "claude mcp add thất bại với mã $addExitCode."
            return
        }
        $getOutput = & claude mcp get codebase-memory-mcp 2>&1
        $getExitCode = $LASTEXITCODE
        $getText = ($getOutput | Out-String).Trim()
    }

    if ($getExitCode -ne 0) {
        Add-Result "Claude MCP" "FAIL" "Đăng ký xong nhưng không đọc lại được MCP config."
        return
    }

    if ($getText -notmatch [regex]::Escape($CbmExe)) {
        Add-Result "Claude MCP" "BLOCKED" "MCP entry đang trỏ executable khác; giữ nguyên, không ghi đè. Kiểm tra: $CbmExe"
        return
    }

    $listOutput = & claude mcp list 2>&1
    $listText = ($listOutput | Out-String).Trim()

    if ($listText -match "codebase-memory-mcp" -and $listText -match "Connected") {
        Add-Result "Claude MCP" "PASS" "codebase-memory-mcp đã Connected."
    } else {
        Add-Result "Claude MCP" "BLOCKED" "Config đã đúng nhưng chưa Connected. Restart Claude Code/terminal rồi chạy 'claude mcp list'."
    }
}

function Ensure-SqlServerMcp {
    if ($SkipSqlServerMcp -or $SkipExternalAiStack) {
        Add-Result "SQL Server MCP" "SKIP" "Đã bỏ qua theo tham số."
        return
    }

    Refresh-ProcessPath

    if (Test-Command "dab") {
        $versionText = (& dab --version 2>&1 | Select-Object -First 1)
        $match = [regex]::Match([string]$versionText, '(\d+\.\d+\.\d+)')
        if ($match.Success -and ([version]$match.Groups[1].Value) -ge [version]"2.0.0") {
            Add-Result "SQL Server MCP" "PASS" "Đã có DAB: $versionText; không cập nhật."
        } else {
            Add-Result "SQL Server MCP" "BLOCKED" "Đã có DAB nhưng version không đạt baseline 2.0: $versionText. Giữ nguyên, không tự nâng cấp."
        }
        return
    }

    if (-not (Test-Command "dotnet")) {
        Add-Result "SQL Server MCP" "BLOCKED" "Thiếu .NET SDK. DAB yêu cầu .NET 8+."
        return
    }

    try {
        $dotnetVersion = (& dotnet --version 2>&1 | Select-Object -First 1)
        $major = [int]($dotnetVersion.Split('.')[0])
        if ($major -lt 8) {
            Add-Result "SQL Server MCP" "BLOCKED" "dotnet hiện tại là $dotnetVersion; DAB yêu cầu .NET 8+."
            return
        }
    } catch {
        Add-Result "SQL Server MCP" "BLOCKED" "Không xác định được dotnet version."
        return
    }

    Write-Host "Đang cài Microsoft Data API builder stable mới nhất cho SQL MCP..." -ForegroundColor Cyan
    & dotnet tool install --global Microsoft.DataApiBuilder
    if ($LASTEXITCODE -ne 0) {
        Add-Result "SQL Server MCP" "FAIL" "dotnet tool install Microsoft.DataApiBuilder thất bại với mã $LASTEXITCODE."
        return
    }

    Refresh-ProcessPath
    if (Test-Command "dab") {
        $version = (& dab --version 2>&1 | Select-Object -First 1)
        Add-Result "SQL Server MCP" "PASS" "Đã cài DAB: $version. Chưa cấu hình database/project."
    } else {
        Add-Result "SQL Server MCP" "BLOCKED" "Đã cài DAB nhưng terminal hiện tại chưa thấy command dab. Mở terminal mới rồi chạy lại."
    }
}

function Ensure-Uv {
    if ($SkipExternalAiStack) {
        Add-Result "uv" "SKIP" "Đã bỏ qua theo -SkipExternalAiStack."
        return $false
    }

    if (Test-Command "uv") {
        $version = (& uv --version 2>&1 | Select-Object -First 1)
        Add-Result "uv" "PASS" "Đã có: $version"
        return $true
    }

    if (-not (Test-Command "winget")) {
        Add-Result "uv" "BLOCKED" "Thiếu winget nên chưa thể cài astral-sh.uv."
        return $false
    }

    Write-Host "Đang cài uv từ WinGet..." -ForegroundColor Cyan
    & winget install --id astral-sh.uv -e --accept-source-agreements --accept-package-agreements --silent
    if ($LASTEXITCODE -ne 0) {
        Add-Result "uv" "FAIL" "winget install astral-sh.uv thất bại với mã $LASTEXITCODE."
        return $false
    }

    Refresh-ProcessPath
    if (-not (Test-Command "uv")) {
        Add-Result "uv" "BLOCKED" "Đã cài uv nhưng terminal hiện tại chưa thấy command. Mở terminal mới rồi chạy lại."
        return $false
    }

    $version = (& uv --version 2>&1 | Select-Object -First 1)
    Add-Result "uv" "PASS" "Đã cài: $version"
    return $true
}


function Test-HeadroomProxyReady {
    try {
        $response = Invoke-WebRequest -UseBasicParsing -Uri "http://127.0.0.1:8787/readyz" -TimeoutSec 2
        return $response.StatusCode -eq 200 -and $response.Content -match '"service"\s*:\s*"headroom-proxy"'
    }
    catch {
        return $false
    }
}

function Ensure-HeadroomWindowsAutostart {
    param([string]$HeadroomExe)

    if (-not $HeadroomExe -or -not (Test-Path -LiteralPath $HeadroomExe)) {
        return $false
    }

    $runtimeDir = Join-Path $env:LOCALAPPDATA "AI-DEV-OS\headroom"
    New-Item -ItemType Directory -Path $runtimeDir -Force | Out-Null

    $launcherPath = Join-Path $runtimeDir "start-headroom.ps1"
    $escapedHeadroom = $HeadroomExe.Replace("'", "''")

    $launcherLines = @(
        '$ErrorActionPreference = "SilentlyContinue"',
        'function Test-Ready {',
        '    try {',
        '        $response = Invoke-WebRequest -UseBasicParsing -Uri "http://127.0.0.1:8787/readyz" -TimeoutSec 2',
        '        return $response.StatusCode -eq 200 -and $response.Content -match ''"service"\s*:\s*"headroom-proxy"''',
        '    } catch {',
        '        return $false',
        '    }',
        '}',
        'if (Test-Ready) { exit 0 }',
        ('$headroomExe = ''' + $escapedHeadroom + ''''),
        'if (-not (Test-Path -LiteralPath $headroomExe)) { exit 2 }',
        '& $headroomExe init hook ensure --profile init-user | Out-Null',
        'for ($i = 0; $i -lt 90; $i++) {',
        '    if (Test-Ready) { exit 0 }',
        '    Start-Sleep -Milliseconds 500',
        '}',
        'exit 3'
    )

    if (-not (Test-Path -LiteralPath $launcherPath)) {
        [System.IO.File]::WriteAllLines($launcherPath,$launcherLines,(New-Object System.Text.UTF8Encoding($true)))
    } else {
        Write-Host "Giữ nguyên Headroom launcher đã tồn tại." -ForegroundColor DarkGray
    }

    # Chỉ tạo registry entry khi chưa có; không ghi đè giá trị người dùng.
    $runKey = "HKCU:\Software\Microsoft\Windows\CurrentVersion\Run"
    $runName = "AI-DEV-OS-Headroom"
    New-Item -Path $runKey -Force | Out-Null
    $existingRun = (Get-ItemProperty -Path $runKey -Name $runName -ErrorAction SilentlyContinue).$runName
    if (-not $existingRun) {
        $runCommand = "powershell.exe -NoProfile -WindowStyle Hidden -ExecutionPolicy Bypass -File `"$launcherPath`""
        New-ItemProperty -Path $runKey -Name $runName -Value $runCommand -PropertyType String | Out-Null
    } else {
        Write-Host "Giữ nguyên Windows autostart entry đã tồn tại." -ForegroundColor DarkGray
    }

    # Start ngay trong lần setup hiện tại để không phải reboot hoặc chạy lệnh repair thủ công.
    & powershell.exe -NoProfile -ExecutionPolicy Bypass -File $launcherPath | Out-Null
    if ($LASTEXITCODE -ne 0) {
        return $false
    }

    return (Test-HeadroomProxyReady)
}

function Ensure-Headroom {
    param([bool]$UvReady)

    if ($SkipExternalAiStack) {
        Add-Result "Headroom" "SKIP" "Đã bỏ qua theo -SkipExternalAiStack."
        return
    }

    if (-not $UvReady) {
        Add-Result "Headroom" "BLOCKED" "Cần uv để cài Headroom trong môi trường tool tách biệt."
        return
    }

    if (-not (Test-Command "headroom")) {
        Write-Host "Headroom chưa có; đang cài stable mới nhất (proxy + MCP)..." -ForegroundColor Cyan
        & uv tool install --reinstall --python 3.13 "headroom-ai[proxy,mcp]"
        if ($LASTEXITCODE -ne 0) {
            Add-Result "Headroom" "FAIL" "uv cài Headroom thất bại với mã $LASTEXITCODE."
            return
        }
    } else {
        $installedVersion = (& headroom --version 2>&1 | Select-Object -First 1)
        Write-Host "Giữ nguyên Headroom đã cài: $installedVersion" -ForegroundColor DarkGray
    }

    try {
        $binDir = (& uv tool dir --bin 2>&1 | Select-Object -First 1)
        if ($binDir -and (Test-Path $binDir)) {
            Ensure-UserPathEntry -Path $binDir
        }
    } catch {
        # Không chặn setup chỉ vì không đọc được tool bin path; verify command phía dưới sẽ quyết định.
    }

    Refresh-ProcessPath
    if (-not (Test-Command "headroom")) {
        Add-Result "Headroom" "BLOCKED" "Đã cài nhưng chưa thấy command headroom. Mở terminal mới rồi chạy lại."
        return
    }

    $version = (& headroom --version 2>&1 | Select-Object -First 1)

    if (-not $SkipMcp -and (Test-Command "claude")) {
        $claudeMcpList = (& claude mcp list 2>&1 | Out-String)
        if ($claudeMcpList -notmatch "(?im)^\s*headroom\b") {
            $previousErrorActionPreference = $ErrorActionPreference
            try {
                $ErrorActionPreference = "Continue"
                $mcpOutput = & headroom mcp install 2>&1
                $mcpExit = $LASTEXITCODE
            }
            finally { $ErrorActionPreference = $previousErrorActionPreference }
            $mcpOutput | ForEach-Object { Write-Host $_ }
            if ($mcpExit -ne 0) {
                Add-Result "Headroom" "BLOCKED" "Headroom đã cài ($version) nhưng không thêm được MCP entry."
                return
            }
        } else {
            Write-Host "Giữ nguyên Headroom MCP entry hiện tại." -ForegroundColor DarkGray
        }

        $claudeSettings = Join-Path $HOME ".claude\settings.json"
        $hasHeadroomSettings = (Test-Path -LiteralPath $claudeSettings) -and
            (Select-String -LiteralPath $claudeSettings -Pattern "headroom" -Quiet)
        if (-not $hasHeadroomSettings) {
            $previousErrorActionPreference = $ErrorActionPreference
            try {
                $ErrorActionPreference = "Continue"
                $installOutput = & headroom init -g --port 8787 claude 2>&1
                $installExit = $LASTEXITCODE
            }
            finally { $ErrorActionPreference = $previousErrorActionPreference }
            $installOutput | ForEach-Object { Write-Host $_ }
            if ($installExit -ne 0) {
                $installDetail = (($installOutput | Select-Object -Last 5) -join " | ").Trim()
                if (-not $installDetail) { $installDetail = "Không có diagnostic output." }
                Add-Result "Headroom" "BLOCKED" "Durable routing cho Claude thất bại: $installDetail"
                return
            }
        } else {
            Write-Host "Giữ nguyên Headroom hooks/routing đã có." -ForegroundColor DarkGray
        }

        $headroomCommand = Get-Command "headroom" -ErrorAction SilentlyContinue
        $headroomExe = if ($headroomCommand) { $headroomCommand.Source } else { $null }

        Write-Host "Đang cấu hình Headroom tự khởi động lại sau Windows reboot/sign-in..." -ForegroundColor Cyan
        if (-not (Ensure-HeadroomWindowsAutostart -HeadroomExe $headroomExe)) {
            Add-Result "Headroom" "BLOCKED" "Đã cấu hình Claude routing nhưng Headroom runtime chưa ready hoặc chưa đăng ký được HKCU autostart. Không để Claude trỏ vào localhost:8787 khi proxy chưa sẵn sàng."
            return
        }
    }

    Add-Result "Headroom" "PASS" "Đã cài upstream: $version; MCP + Claude routing + Windows user autostart sẵn sàng. Setup một lần; sau reboot/sign-in Headroom tự ensure runtime trước khi dùng Claude. SessionStart hook chỉ là lớp recovery bổ sung."
}

function Invoke-ClaudePluginCommand {
    param(
        [string[]]$SingularArgs,
        [string[]]$PluralArgs
    )

    # Windows PowerShell 5.1 có thể biến stderr của native command thành ErrorRecord.
    # Tạm hạ ErrorActionPreference để lấy exit code/output và tự xử lý fallback.
    $previousErrorActionPreference = $ErrorActionPreference
    try {
        $ErrorActionPreference = "Continue"

        $output = & claude @SingularArgs 2>&1
        $exitCode = $LASTEXITCODE
        $text = ($output | Out-String)

        if ($exitCode -eq 0 -or $text -match "already|installed|enabled|exists|configured") {
            return [PSCustomObject]@{ Success = $true; Output = $output; ExitCode = $exitCode }
        }

        if ($PluralArgs -and $PluralArgs.Count -gt 0) {
            $fallbackOutput = & claude @PluralArgs 2>&1
            $fallbackExit = $LASTEXITCODE
            $fallbackText = ($fallbackOutput | Out-String)
            $combined = @($output) + @($fallbackOutput)

            if ($fallbackExit -eq 0 -or $fallbackText -match "already|installed|enabled|exists|configured") {
                return [PSCustomObject]@{ Success = $true; Output = $combined; ExitCode = $fallbackExit }
            }

            return [PSCustomObject]@{ Success = $false; Output = $combined; ExitCode = $fallbackExit }
        }

        return [PSCustomObject]@{ Success = $false; Output = $output; ExitCode = $exitCode }
    }
    finally {
        $ErrorActionPreference = $previousErrorActionPreference
    }
}
function Ensure-Ponytail {
    if ($SkipExternalAiStack) {
        Add-Result "Ponytail" "SKIP" "Đã bỏ qua theo -SkipExternalAiStack."
        return
    }

    if (-not (Test-Command "claude")) {
        Add-Result "Ponytail" "BLOCKED" "Không tìm thấy Claude Code CLI."
        return
    }

    if (-not (Test-Command "node")) {
        Add-Result "Ponytail" "BLOCKED" "Thiếu Node.js trên PATH; Ponytail Claude hooks cần Node."
        return
    }

    $pluginList = (& claude plugin list 2>&1 | Out-String)
    if ($pluginList -match "(?im)ponytail@ponytail|ponytail") {
        Add-Result "Ponytail" "PASS" "Đã cài plugin; giữ nguyên, không cài lại."
        return
    }

    Write-Host "Đang thêm Ponytail marketplace upstream..." -ForegroundColor Cyan
    $market = Invoke-ClaudePluginCommand -SingularArgs @("plugin", "marketplace", "add", "DietrichGebert/ponytail") -PluralArgs @("plugins", "marketplace", "add", "DietrichGebert/ponytail")
    $market.Output | ForEach-Object { Write-Host $_ }

    if (-not $market.Success) {
        Add-Result "Ponytail" "FAIL" "Không thêm được Ponytail marketplace."
        return
    }

    Write-Host "Đang cài Ponytail plugin upstream..." -ForegroundColor Cyan
    $install = Invoke-ClaudePluginCommand -SingularArgs @("plugin", "install", "ponytail@ponytail") -PluralArgs @("plugins", "install", "ponytail@ponytail")
    $install.Output | ForEach-Object { Write-Host $_ }

    if (-not $install.Success) {
        Add-Result "Ponytail" "FAIL" "Không cài được Ponytail plugin."
        return
    }

    Add-Result "Ponytail" "PASS" "Đã cài plugin upstream. Default mode của Ponytail là full; restart/reload Claude để hooks hoạt động."
}

function Ensure-MattPocockSkills {
    if ($SkipExternalAiStack) {
        Add-Result "Matt Pocock skills" "SKIP" "Đã bỏ qua theo -SkipExternalAiStack."
        return
    }

    if (-not (Test-Command "claude")) {
        Add-Result "Matt Pocock skills" "BLOCKED" "Không tìm thấy Claude Code CLI."
        return
    }

    $pluginList = (& claude plugin list 2>&1 | Out-String)
    if ($pluginList -match "(?im)mattpocock-skills") {
        Add-Result "Matt Pocock skills" "PASS" "Đã cài plugin; giữ nguyên, không cài lại."
        return
    }

    Write-Host "Đang cài mattpocock-skills upstream..." -ForegroundColor Cyan

    # Upstream repo có marketplace riêng tên "mattpocock".
    # Thử marketplace đang cấu hình trước; nếu chưa có thì add repo marketplace rồi cài qualified plugin.
    $install = Invoke-ClaudePluginCommand -SingularArgs @("plugin", "install", "mattpocock-skills") -PluralArgs @("plugins", "install", "mattpocock-skills")
    $install.Output | ForEach-Object { Write-Host $_ }

    if (-not $install.Success) {
        Write-Host "mattpocock-skills chưa có trong marketplace hiện tại; đang thêm marketplace upstream mattpocock/skills..." -ForegroundColor Cyan
        $market = Invoke-ClaudePluginCommand -SingularArgs @("plugin", "marketplace", "add", "mattpocock/skills") -PluralArgs @("plugins", "marketplace", "add", "mattpocock/skills")
        $market.Output | ForEach-Object { Write-Host $_ }

        if (-not $market.Success) {
            Add-Result "Matt Pocock skills" "FAIL" "Không thêm được upstream marketplace mattpocock/skills."
            return
        }

        $install = Invoke-ClaudePluginCommand -SingularArgs @("plugin", "install", "mattpocock-skills@mattpocock") -PluralArgs @("plugins", "install", "mattpocock-skills@mattpocock")
        $install.Output | ForEach-Object { Write-Host $_ }
    }

    if (-not $install.Success) {
        Add-Result "Matt Pocock skills" "FAIL" "Không cài được mattpocock-skills upstream kể cả sau khi thêm marketplace mattpocock/skills."
        return
    }

    Add-Result "Matt Pocock skills" "PASS" "Đã cài upstream. Mỗi repo chạy /setup-matt-pocock-skills một lần trước khi dùng workflow của bộ skill."
}

function Ensure-PersonalUpdater {
    $installer = Join-Path $RepoRoot "tools\install-personal-updater.ps1"
    if (-not (Test-Path $installer)) {
        Add-Result "Personal updater" "FAIL" "Thiếu tools/install-personal-updater.ps1 trong AI-DEV-OS."
        return
    }

    $targetSkill = Join-Path $HOME ".claude\skills\update-ai-dev-os\SKILL.md"
    $targetApplySkill = Join-Path $HOME ".claude\skills\apply-ai-dev-os\SKILL.md"
    $hasUpdater = Test-Path -LiteralPath $targetSkill
    $hasApply = Test-Path -LiteralPath $targetApplySkill
    if ($hasUpdater -and $hasApply) {
        Add-Result "Personal updater" "PASS" "Đã có updater/apply skill; giữ nguyên, không ghi đè."
        return
    }
    if ($hasUpdater -or $hasApply) {
        Add-Result "Personal updater" "BLOCKED" "Chỉ tồn tại một trong hai global skill; giữ nguyên để tránh ghi đè file người dùng."
        return
    }

    try {
        & powershell -NoProfile -ExecutionPolicy Bypass -File $installer
        if ($LASTEXITCODE -ne 0) {
            Add-Result "Personal updater" "FAIL" "Installer updater thất bại với mã $LASTEXITCODE."
            return
        }
        Add-Result "Personal updater" "PASS" "Đã cài/refresh /update-ai-dev-os cho user hiện tại."
    } catch {
        Add-Result "Personal updater" "FAIL" $_.Exception.Message
    }
}

if ($SelfTest) {
    $scriptText = Get-Content $PSCommandPath -Raw

    $required = @(
        '$installOutput = & powershell',
        '$CodebaseMemoryInstallerCommit = "a5b248f47272413189746589b9a2c551c6b6c5ec"',
        '$CodebaseMemoryVersion = "v0.12.1"',
        '$env:CBM_DOWNLOAD_URL = $CodebaseMemoryReleaseUrl',
        'Invoke-WebRequest -UseBasicParsing -Uri $CodebaseMemoryInstallerUrl -OutFile $installer',
        'claude mcp add --transport stdio --scope user codebase-memory-mcp -- $CbmExe',
        'claude mcp get codebase-memory-mcp',
        'claude mcp list',
        '[switch]$SkipSqlServerMcp',
        '[switch]$SkipExternalAiStack',
        'dotnet tool install --global Microsoft.DataApiBuilder',
        'uv tool install --reinstall --python 3.13 "headroom-ai[proxy,mcp]"',
        'headroom mcp install',
        'headroom init -g --port 8787 claude',
        'Invoke-ClaudePluginCommand',
        'DietrichGebert/ponytail',
        'ponytail@ponytail',
        'mattpocock/skills',
        'mattpocock-skills@mattpocock',
        'mattpocock-skills',
        'Ensure-UserPathEntry',
        'Ensure-CodebaseMemoryShim',
        'Ensure-CodebaseMemoryAutoIndex',
        'Chỉ đặt default cho key chưa tồn tại',
        'codebase-memory-mcp.cmd',
        'Giữ nguyên shim codebase-memory-mcp đã tồn tại; không ghi đè.',
        'Giữ nguyên Headroom launcher đã tồn tại',
        'Giữ nguyên Windows autostart entry đã tồn tại',
        'npm install -g repomix@latest',
        'if (-not (Test-Command "headroom"))',
        'if (-not (Test-Command "repomix"))',
        'Đã cài plugin; giữ nguyên, không cài lại.',
        'Đã có updater/apply skill; giữ nguyên, không ghi đè.',
        'Luôn ưu tiên binary thật',
        '[5/12] Kiểm tra codebase-memory-mcp...',
        'Đã cài DAB'
    )

    foreach ($needle in $required) {
        if (-not $scriptText.Contains($needle)) {
            throw "SELF-TEST FAIL: thiếu contract '$needle'."
        }
    }

    Write-Host "SELF-TEST PASS: machine setup MCP flow."
    exit 0
}

Write-Host ""
Write-Host "AI-DEV-OS - THIẾT LẬP TOOL CHO MÁY DEV" -ForegroundColor Cyan
Write-Host "Repo nguồn: $RepoRoot"
Write-Host ""
Write-Host "Script này chỉ cài tool cấp máy/user. Không sửa .mcp.json của project." -ForegroundColor DarkGray
Write-Host "CodeGraph: KHÔNG cài vì overlap với codebase-memory-mcp." -ForegroundColor DarkGray
Write-Host ""

Write-Host "[1/12] Kiểm tra winget..." -ForegroundColor Cyan
Ensure-Winget
Write-Host "[2/12] Kiểm tra ripgrep..." -ForegroundColor Cyan
Ensure-WingetPackage -DisplayName "ripgrep" -CommandName "rg" -PackageId "BurntSushi.ripgrep.MSVC"
Write-Host "[3/12] Kiểm tra ast-grep..." -ForegroundColor Cyan
Ensure-WingetPackage -DisplayName "ast-grep" -CommandName "ast-grep" -PackageId "ast-grep.ast-grep"
Write-Host "[4/12] Kiểm tra Repomix..." -ForegroundColor Cyan
Ensure-Repomix
Write-Host "[5/12] Kiểm tra codebase-memory-mcp..." -ForegroundColor Cyan
$cbmExe = Ensure-CodebaseMemory
Write-Host "[6/12] Kiểm tra Claude MCP..." -ForegroundColor Cyan
Ensure-ClaudeMcp -CbmExe $cbmExe
Write-Host "[7/12] Kiểm tra uv..." -ForegroundColor Cyan
$uvReady = Ensure-Uv
Write-Host "[8/12] Kiểm tra Headroom..." -ForegroundColor Cyan
Ensure-Headroom -UvReady $uvReady
Write-Host "[9/12] Kiểm tra Ponytail..." -ForegroundColor Cyan
Ensure-Ponytail
Write-Host "[10/12] Kiểm tra Matt Pocock skills..." -ForegroundColor Cyan
Ensure-MattPocockSkills
Write-Host "[11/12] Kiểm tra SQL Server MCP..." -ForegroundColor Cyan
Ensure-SqlServerMcp
Write-Host "[12/12] Kiểm tra personal updater..." -ForegroundColor Cyan
Ensure-PersonalUpdater

Write-Host ""
Write-Host "TÓM TẮT THIẾT LẬP" -ForegroundColor Cyan
Write-Host "------------------"

foreach ($item in $Results) {
    $color = switch ($item.Status) {
        "PASS" { "Green" }
        "SKIP" { "DarkGray" }
        "BLOCKED" { "Yellow" }
        default { "Red" }
    }
    Write-Host ("[{0}] {1}: {2}" -f $item.Status, $item.Name, $item.Detail) -ForegroundColor $color
}

$failed = @($Results | Where-Object { $_.Status -eq "FAIL" }).Count
$blocked = @($Results | Where-Object { $_.Status -eq "BLOCKED" }).Count

Write-Host ""
if ($failed -gt 0) {
    Write-Host "KẾT QUẢ: FAIL - có $failed lỗi cần xử lý." -ForegroundColor Red
    exit 1
}
if ($blocked -gt 0) {
    Write-Host "KẾT QUẢ: PARTIAL - có $blocked mục BLOCKED. Xử lý các mục trên rồi chạy lại script." -ForegroundColor Yellow
    exit 2
}

Write-Host "KẾT QUẢ: PASS - máy đã sẵn sàng; có thể chạy lại script an toàn." -ForegroundColor Green
Write-Host "Restart Claude Code rồi dùng /mcp để xác nhận codebase-memory-mcp Connected." -ForegroundColor Green
Write-Host ""
Write-Host "Lưu ý: setup mặc định cài toàn bộ upstream stack đã chuẩn hóa: codebase-memory-mcp, Headroom, Ponytail, mattpocock-skills và Microsoft SQL MCP/DAB." -ForegroundColor DarkGray
Write-Host "SQL Server MCP chỉ cài CLI; database config/connection/permission vẫn là project-specific và phải least privilege." -ForegroundColor DarkGray
Write-Host "Mỗi product repo cần chạy /setup-matt-pocock-skills một lần nếu muốn dùng đầy đủ workflow Matt Pocock." -ForegroundColor DarkGray
