param(
  [string]$InputXlsx = "",                 # ex: inputs/echantillons_renomes.xlsx
  [string]$InputCsv  = "inputs/samples.csv",
  [string]$ConfigPath = "config/pipeline.json",
  [ValidateSet("download","qc","qiime2","r")][string]$StartFrom = "download",
  [switch]$SkipQC,
  [switch]$SkipR
)

$ErrorActionPreference = "Stop"
Set-StrictMode -Version Latest

$ProjectRoot = (Resolve-Path $PSScriptRoot).Path

. "$ProjectRoot/src/lib.ps1"
. "$ProjectRoot/src/convert-input.ps1"
. "$ProjectRoot/src/download-sra.ps1"
. "$ProjectRoot/src/build-manifest.ps1"
. "$ProjectRoot/src/qc.ps1"
. "$ProjectRoot/src/auto-trim.ps1"
. "$ProjectRoot/src/qiime2-pipeline.ps1"

Assert-DockerRunning
Assert-PathExists (Join-Path $ProjectRoot $ConfigPath) "Config introuvable"
$config = Read-Json (Join-Path $ProjectRoot $ConfigPath)

Ensure-Dir (Join-Path $ProjectRoot "logs")
$logFile = Join-Path $ProjectRoot ("logs/run_" + (Get-Date -Format "yyyyMMdd_HHmmss") + ".log")
Start-Transcript -Path $logFile | Out-Null

try {
  # 0) Convert input Excel -> samples.csv if provided
  if ($InputXlsx -and $InputXlsx.Trim() -ne "") {
    Write-Section "0) Conversion Excel -> samples.csv"
    Convert-InputToSamplesCsv -InputXlsxRel $InputXlsx -OutCsvRel "inputs/samples.csv" -Config $config
    $InputCsv = "inputs/samples.csv"
  }

  $samplesCsvPath = Join-Path $ProjectRoot $InputCsv
  Assert-PathExists $samplesCsvPath "samples.csv introuvable"

  # 1) Download
  if ($StartFrom -eq "download") {
    Write-Section "1) Téléchargement SRA -> FASTQ"
    Download-SRAFastq -SamplesCsv $samplesCsvPath -Config $config
  } else {
    Write-Info "StartFrom=$StartFrom : téléchargement ignoré."
  }

  # 2) Build manifest (always)
  Write-Section "2) Génération manifest QIIME2"
  $manifest = Join-Path $ProjectRoot "qiime2/manifest.tsv"
  Build-Qiime2Manifest -SamplesCsv $samplesCsvPath -OutManifestTsv $manifest

  # 2b) Build QIIME2 metadata TSV (required by QIIME2; samples.csv is comma-separated)
  $metadataTsv = Join-Path $ProjectRoot "inputs/metadata.tsv"
  Build-Qiime2MetadataTsv -SamplesCsv $samplesCsvPath -OutTsv $metadataTsv

  # 3) QC
  if (-not $SkipQC) {
    if ($StartFrom -in @("download","qc")) {
      Write-Section "3) QC (FastQC + MultiQC)"
      Invoke-QC -Config $config
    } else {
      Write-Info "StartFrom=$StartFrom : QC ignoré."
    }
  } else {
    Write-Info "QC ignoré (-SkipQC)."
  }

  
# === AUTO-TRIM/TRUNC depuis FastQC (Option B) ===
if ($config.auto_trim -and $config.auto_trim.enabled -eq $true) {
  if ($SkipQC -or ($StartFrom -notin @("download","qc"))) {
    Write-Info "AUTO-TRIM activé mais QC non exécuté (SkipQC ou StartFrom=$StartFrom). Utilisation des valeurs DADA2 du config."
  } else {
    $fastqcDir = Join-Path $ProjectRoot "results/qc/fastqc"
    $auto = Suggest-Dada2ParamsFromFastqcDir `
              -FastqcDir $fastqcDir `
              -Qmin ([int]$config.auto_trim.qmin) `
              -Metric $config.auto_trim.metric `
              -AcrossSamplesPercentile ([int]$config.auto_trim.across_samples_percentile)

    $auto = Enforce-OverlapCheck `
              -Auto $auto `
              -ExpectedAmpliconBp ([int]$config.auto_trim.expected_amplicon_bp) `
              -MinOverlapBp ([int]$config.auto_trim.min_overlap_bp) `
              -MaxLenHint ([int]$config.auto_trim.max_read_len_hint)

    $config.dada2.trim_left_f = [int]$auto.trim_left_f
    $config.dada2.trim_left_r = [int]$auto.trim_left_r
    $config.dada2.trunc_len_f = [int]$auto.trunc_len_f
    $config.dada2.trunc_len_r = [int]$auto.trunc_len_r

    Write-Info "[AUTO-TRIM] trim_left_f=$($config.dada2.trim_left_f) trunc_len_f=$($config.dada2.trunc_len_f)"
    Write-Info "[AUTO-TRIM] trim_left_r=$($config.dada2.trim_left_r) trunc_len_r=$($config.dada2.trunc_len_r)"
  }
}

  # 4) QIIME2
  if ($StartFrom -in @("download","qc","qiime2")) {
    Write-Section "4) QIIME2 + DADA2 + Taxonomie + Exports"
    Invoke-Qiime2Pipeline -Config $config
  } else {
    Write-Info "StartFrom=$StartFrom : QIIME2 ignoré."
  }

  # 5) R
  if (-not $SkipR) {
    Write-Section "5) Stats R"
    $mount = Get-MountArg $ProjectRoot
    $rimg = $config.r_image

    Invoke-Checked "docker" @("run","--rm","-v",$mount,$rimg,"bash","-lc",@"
set -e

# Persister les packages R entre les runs (dans le projet)
mkdir -p /data/r_lib
export R_LIBS_USER=/data/r_lib

# CRAN + Bioconductor (phyloseq est Bioconductor)
R -q -e 'options(repos="https://cloud.r-project.org");
  if (!requireNamespace("BiocManager", quietly=TRUE)) install.packages("BiocManager");
  cran <- c("tidyverse","vegan");
  for (p in cran) if (!requireNamespace(p, quietly=TRUE)) install.packages(p);
  if (!requireNamespace("phyloseq", quietly=TRUE)) BiocManager::install("phyloseq", ask=FALSE, update=FALSE);
  # garde-fou
  if (!requireNamespace("tidyverse", quietly=TRUE)) quit(status=1);
  if (!requireNamespace("vegan", quietly=TRUE)) quit(status=1);
  if (!requireNamespace("phyloseq", quietly=TRUE)) quit(status=1);'

Rscript /data/r/phyloseq_stats.R
"@)
  } else {
    Write-Info "R ignoré (-SkipR)."
  }

  Write-Section "Terminé ✅"
  Write-Info "Logs:     $logFile"
  Write-Info "QIIME2:   $ProjectRoot/qiime2"
  Write-Info "Results:  $ProjectRoot/results"
}
finally {
  Stop-Transcript | Out-Null
}
