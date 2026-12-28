#Requires -Version 5.1
<#
.SYNOPSIS
    Заливает проект в репозиторий GitHub.

.DESCRIPTION
    Что делает скрипт:
      1. проверяет git и работает в папке, где лежит сам скрипт;
      2. делает git init (ветка main) и коммитит изменения;
      3. если origin ещё нет — создаёт публичный репозиторий через GitHub CLI (gh)
         и пушит туда код; если gh не подходит, можно передать URL готового репозитория;
      4. повторный запуск безопасен: лишних коммитов и дублей origin не будет.

    По умолчанию создаётся ПУБЛИЧНЫЙ репозиторий: только так cron каждые 5 минут
    в GitHub Actions остаётся бесплатным.

.PARAMETER RepoName
    Имя репозитория на GitHub. По умолчанию: litvin-bot.

.PARAMETER Visibility
    public (по умолчанию) или private.

.PARAMETER Description
    Описание репозитория на GitHub.

.PARAMETER RepoUrl
    URL уже созданного пустого репозитория, например https://github.com/user/repo.git.
    Если указан, скрипт не создаёт репозиторий через gh, а просто добавляет origin и пушит.

.PARAMETER CommitMessage
    Сообщение коммита. По умолчанию: "init telegram bot".

.PARAMETER DryRun
    Показать план действий, ничего не менять и не пушить.

.EXAMPLE
    .\push_to_github.ps1

.EXAMPLE
    .\push_to_github.ps1 -RepoName litvin-bot-prod

.EXAMPLE
    .\push_to_github.ps1 -RepoUrl https://github.com/user/my-bot.git

.EXAMPLE
    .\push_to_github.ps1 -DryRun
#>
[CmdletBinding()]
param(
    [string]$RepoName = "litvin-bot",
    [ValidateSet("public", "private")]
    [string]$Visibility = "public",
    [string]$Description = "Telegram bot on aiogram 3 + DeepSeek, runs by cron in GitHub Actions",
    [string]$RepoUrl = "",
    [string]$CommitMessage = "init telegram bot",
    [switch]$DryRun
)

Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"

$ProjectDir = $PSScriptRoot
if (-not $ProjectDir) {
    $ProjectDir = (Get-Location).Path
}

function Write-Step {
    param([string]$Text)
    Write-Host "`n==> $Text" -ForegroundColor Cyan
}

function Write-Ok {
    param([string]$Text)
    Write-Host "    [ok] $Text" -ForegroundColor Green
}

function Write-Note {
    param([string]$Text)
    Write-Host "    $Text" -ForegroundColor DarkGray
}

function Write-Warn {
    param([string]$Text)
    Write-Host "    [!] $Text" -ForegroundColor Yellow
}

function Stop-Script {
    param([string]$Text)
    Write-Host "`nошибка: $Text" -ForegroundColor Red
    exit 1
}

# Запускает команду только на чтение и возвращает код возврата и строки вывода.
function Invoke-Capture {
    param(
        [Parameter(Mandatory = $true)][string]$FilePath,
        [Parameter(Mandatory = $true)][string[]]$Arguments
    )
    $previous = $ErrorActionPreference
    $ErrorActionPreference = "Continue"
    try {
        $lines = @(& $FilePath @Arguments 2>$null)
        $exitCode = $LASTEXITCODE
    }
    finally {
        $ErrorActionPreference = $previous
    }
    return [pscustomobject]@{
        ExitCode = $exitCode
        Output   = $lines
    }
}

# Печатает команду и выполняет её; в dry-run только печатает.
function Invoke-Mutating {
    param(
        [Parameter(Mandatory = $true)][string]$FilePath,
        [Parameter(Mandatory = $true)][string[]]$Arguments
    )
    Write-Note ("$FilePath " + ($Arguments -join " "))
    if ($DryRun) {
        Write-Note "(dry-run: пропускаю)"
        return
    }
    & $FilePath @Arguments
    if ($LASTEXITCODE -ne 0) {
        Stop-Script ("$FilePath " + ($Arguments -join " ") + " завершился с кодом $LASTEXITCODE")
    }
}

function Invoke-Git {
    param([Parameter(Mandatory = $true)][string[]]$Arguments)
    Invoke-Mutating -FilePath "git" -Arguments $Arguments
}

function Invoke-Gh {
    param([Parameter(Mandatory = $true)][string[]]$Arguments)
    Invoke-Mutating -FilePath "gh" -Arguments $Arguments
}

function Send-Push {
    Write-Note "git push -u origin main"
    if ($DryRun) {
        Write-Note "(dry-run: пропускаю)"
        return
    }
    & git push -u origin main
    if ($LASTEXITCODE -ne 0) {
        Stop-Script "git push не прошёл. проверь вход в GitHub: 'gh auth login' и 'gh auth setup-git' (или войди в окне Git Credential Manager) и запусти скрипт ещё раз"
    }
}

# Достаёт owner/repo из HTTPS или SSH ссылки на GitHub. Для других URL возвращает "".
function Get-GitHubFullName {
    param([string]$Url)
    if ($Url -match '^https?://(?:www\.)?github\.com/([^/]+)/([^/#?]+?)(?:\.git)?/?$') {
        return "$($Matches[1])/$($Matches[2])"
    }
    if ($Url -match '^git@github\.com:([^/]+)/([^/]+?)(?:\.git)?/?$') {
        return "$($Matches[1])/$($Matches[2])"
    }
    if ($Url -match '^ssh://git@github\.com/([^/]+)/([^/]+?)(?:\.git)?/?$') {
        return "$($Matches[1])/$($Matches[2])"
    }
    return ""
}

Push-Location -LiteralPath $ProjectDir
try {
    Write-Host "проект: $ProjectDir"
    if ($DryRun) {
        Write-Host "режим: dry-run (ничего не меняю и не пушу)" -ForegroundColor Yellow
    }
    else {
        Write-Host "режим: $Visibility"
    }

    if ($Visibility -eq "private") {
        Write-Warn "приватный репозиторий: бесплатные 2000 минут Actions в месяц cron каждые 5 минут сожрёт очень быстро; для бесплатного запуска нужно public"
    }
    if (-not $RepoUrl -and ($RepoName -notmatch '^[A-Za-z0-9._-]+$')) {
        Stop-Script "RepoName может содержать только латинские буквы, цифры, точку, дефис и подчёркивание"
    }

    # ------------------------------------------------------------------
    Write-Step "проверяю git и GitHub CLI"
    if (-not (Get-Command git -ErrorAction SilentlyContinue)) {
        Stop-Script "git не найден. установи Git for Windows: https://git-scm.com/download/win"
    }
    $gitVersion = (& git --version) -join " "
    Write-Ok $gitVersion

    $ghLogin = ""
    $ghReady = $false
    if (Get-Command gh -ErrorAction SilentlyContinue) {
        $auth = Invoke-Capture -FilePath "gh" -Arguments @("auth", "status")
        if ($auth.ExitCode -eq 0) {
            $loginRes = Invoke-Capture -FilePath "gh" -Arguments @("api", "user", "--jq", ".login")
            if ($loginRes.ExitCode -eq 0 -and @($loginRes.Output).Count -gt 0) {
                $firstLine = @($loginRes.Output)[0]
                if ($null -ne $firstLine) {
                    $candidate = $firstLine.ToString().Trim()
                    if ($candidate) {
                        $ghLogin = $candidate
                        $ghReady = $true
                    }
                }
            }
        }
        if ($ghReady) {
            Write-Ok "gh авторизован как $ghLogin"
        }
        else {
            Write-Warn "gh установлен, но не авторизован (нужно 'gh auth login')"
        }
    }
    else {
        Write-Warn "gh не установлен (для автосоздания репозитория нужен GitHub CLI: https://cli.github.com)"
    }

    # ------------------------------------------------------------------
    Write-Step "1/3. готовлю git-репозиторий и коммит"
    $hasGit = Test-Path -LiteralPath (Join-Path $ProjectDir ".git")
    $originUrl = ""
    $currentBranch = ""
    if ($hasGit) {
        $originRes = Invoke-Capture -FilePath "git" -Arguments @("remote", "get-url", "origin")
        if ($originRes.ExitCode -eq 0 -and @($originRes.Output).Count -gt 0) {
            $originUrl = (@($originRes.Output)[0]).ToString().Trim()
        }
        $branchRes = Invoke-Capture -FilePath "git" -Arguments @("symbolic-ref", "--short", "HEAD")
        if ($branchRes.ExitCode -eq 0 -and @($branchRes.Output).Count -gt 0) {
            $currentBranch = (@($branchRes.Output)[0]).ToString().Trim()
        }
    }

    if (-not $hasGit) {
        Invoke-Git -Arguments @("init", "-b", "main")
    }
    elseif ($currentBranch -ne "main") {
        Write-Note "переименовываю ветку '$currentBranch' в 'main'"
        Invoke-Git -Arguments @("branch", "-M", "main")
    }
    else {
        Write-Ok "git уже инициализирован, ветка main"
    }

    # Если git user.name / user.email не настроены, ставим локально,
    # чтобы коммит не упал с "Author identity unknown".
    $osUser = "user"
    if ($env:USERNAME) {
        $osUser = $env:USERNAME
    }
    elseif ($env:USER) {
        $osUser = $env:USER
    }
    $fallbackName = $osUser
    $fallbackEmail = "$osUser@users.noreply.github.com"
    if ($ghReady) {
        $fallbackName = $ghLogin
        $fallbackEmail = "$ghLogin@users.noreply.github.com"
    }

    $identityChecks = @(
        @{ Key = "user.name"; Fallback = $fallbackName },
        @{ Key = "user.email"; Fallback = $fallbackEmail }
    )
    foreach ($item in $identityChecks) {
        $conf = Invoke-Capture -FilePath "git" -Arguments @("config", $item.Key)
        $currentValue = ""
        if ($conf.ExitCode -eq 0 -and @($conf.Output).Count -gt 0) {
            $currentValue = (@($conf.Output)[0]).ToString().Trim()
        }
        if (-not $currentValue) {
            Write-Warn "git $($item.Key) не настроен, ставлю локально: $($item.Fallback)"
            Invoke-Git -Arguments @("config", $item.Key, $item.Fallback)
        }
    }

    Invoke-Git -Arguments @("add", "-A")
    if ($DryRun) {
        Write-Note "проверил бы изменения и закоммитил: $CommitMessage"
    }
    else {
        $staged = Invoke-Capture -FilePath "git" -Arguments @("diff", "--cached", "--quiet")
        $head = Invoke-Capture -FilePath "git" -Arguments @("rev-parse", "--verify", "HEAD")
        if ($staged.ExitCode -ne 0) {
            Invoke-Git -Arguments @("commit", "-m", $CommitMessage)
            Write-Ok "сделан коммит: $CommitMessage"
        }
        elseif ($head.ExitCode -ne 0) {
            Stop-Script "нечего коммитить: в папке нет файлов"
        }
        else {
            Write-Ok "изменений нет, новый коммит не нужен"
        }
    }

    # ------------------------------------------------------------------
    Write-Step "2/3. определяю репозиторий на GitHub"
    $repoFullName = ""
    $needsCreate = $false

    if ($originUrl) {
        $repoFullName = Get-GitHubFullName -Url $originUrl
        Write-Ok "origin уже настроен: $originUrl"
    }
    elseif ($RepoUrl) {
        Invoke-Git -Arguments @("remote", "add", "origin", $RepoUrl)
        $originUrl = $RepoUrl
        $repoFullName = Get-GitHubFullName -Url $RepoUrl
        Write-Ok "добавлен origin: $RepoUrl"
    }
    else {
        if (-not $ghReady) {
            $hint = "создай пустой репозиторий на https://github.com/new и запусти скрипт с его URL: .\push_to_github.ps1 -RepoUrl https://github.com/<ник>/<репо>.git"
            if (Get-Command gh -ErrorAction SilentlyContinue) {
                Stop-Script "GitHub CLI (gh) не авторизован. либо выполни 'gh auth login', либо $hint"
            }
            Stop-Script "GitHub CLI (gh) не найден. либо установи его (https://cli.github.com) и выполни 'gh auth login', либо $hint"
        }

        $repoFullName = "$ghLogin/$RepoName"
        $view = Invoke-Capture -FilePath "gh" -Arguments @("repo", "view", $repoFullName, "--json", "nameWithOwner")
        if ($view.ExitCode -eq 0) {
            Write-Warn "репозиторий $repoFullName уже существует — добавлю его как origin и запушу"
            $originUrl = "https://github.com/$repoFullName.git"
            if ($DryRun) {
                Write-Note "git remote add origin $originUrl (dry-run: пропускаю)"
            }
            else {
                Invoke-Git -Arguments @("remote", "add", "origin", $originUrl)
            }
        }
        else {
            $needsCreate = $true
            Write-Note "репозитория $repoFullName ещё нет — создам"
        }
    }

    # ------------------------------------------------------------------
    Write-Step "3/3. заливаю код на GitHub"
    if ($needsCreate) {
        Invoke-Gh -Arguments @(
            "repo", "create", $repoFullName, "--$Visibility",
            "--description", $Description,
            "--source", ".", "--remote", "origin", "--push"
        )
        $originUrl = "https://github.com/$repoFullName.git"
    }
    elseif ($originUrl) {
        Send-Push
    }
    else {
        Stop-Script "не удалось определить репозиторий для пуша"
    }

    # ------------------------------------------------------------------
    Write-Step "готово"
    if ($DryRun) {
        Write-Host "    это был dry-run: ничего не изменено и не отправлено" -ForegroundColor Yellow
    }
    if ($repoFullName) {
        Write-Host "    репозиторий: https://github.com/$repoFullName"
        Write-Host "    секреты:     https://github.com/$repoFullName/settings/secrets/actions"
        Write-Host "    actions:     https://github.com/$repoFullName/actions"
    }
    elseif ($originUrl) {
        Write-Host "    origin: $originUrl"
    }
    Write-Host "    дальше: добавь секреты BOT_TOKEN, CHAT_ID, DEEPSEEK_API_KEY и запусти workflow 'Telegram bot' вручную."
}
finally {
    Pop-Location
}
