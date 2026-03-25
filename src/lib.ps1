Set-StrictMode -Version Latest

function Write-Section([string]$msg) {
  Write-Host ""
  Write-Host "========================================"
  Write-Host $msg
  Write-Host "========================================"
}

function Write-Info([string]$msg) { Write-Host "[INFO] $msg" }
function Write-Warn([string]$msg) { Write-Warning $msg }

function Assert-PathExists([string]$path, [string]$errMsg) {
  if (-not (Test-Path $path)) { throw "$errMsg : $path" }
}

function Assert-DockerRunning {
  try { docker info | Out-Null }
  catch { throw "Docker n'est pas disponible. Lance Docker Desktop puis réessaie." }
}

function Invoke-Checked {
  param(
    [Parameter(Mandatory=$true)][string]$cmd,
    [Parameter(ValueFromRemainingArguments=$true)][string[]]$args
  )

  if (-not $args -or $args.Count -eq 0) {
    throw "Invoke-Checked: aucun argument fourni pour '$cmd' (ex: $cmd run ...)."
  }

  Write-Info ("CMD: " + $cmd + " " + ($args -join " "))
  & $cmd @args
  if ($LASTEXITCODE -ne 0) {
    throw "Commande échouée (exit=$LASTEXITCODE): $cmd"
  }
}


function Get-ProjectRoot {
  return (Resolve-Path $PSScriptRoot/..).Path
}

function Get-MountArg([string]$ProjectRoot) {
  # Windows Docker Desktop: "C:\path:/data" - works if drive is shared
  return "$ProjectRoot`:/data"
}

function Ensure-Dir([string]$p) {
  New-Item -ItemType Directory -Force -Path $p | Out-Null
}

function Read-Json([string]$path) {
  return (Get-Content $path -Raw | ConvertFrom-Json)
}

function Get-ProjectMountArg([string]$ProjectRoot) {
  $root = (Resolve-Path $ProjectRoot).Path
  return "$root`:/data"
}

