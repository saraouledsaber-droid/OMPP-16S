function Download-SRAFastq {
  param(
    [Parameter(Mandatory=$true)][string]$SamplesCsv,
    [Parameter(Mandatory=$true)]$Config
  )

  # racine du projet (src/..)
  $ProjectRoot = (Resolve-Path (Join-Path $PSScriptRoot "..")).Path

  if (-not (Test-Path $SamplesCsv)) { throw "SamplesCsv introuvable: $SamplesCsv" }

# Image sra-tools (robuste: marche avec PSCustomObject ou Hashtable, et avec StrictMode)
$img = $null

if ($null -ne $Config) {
  if ($Config -is [hashtable]) {
    if ($Config.ContainsKey('sratools_image')) { $img = $Config['sratools_image'] }
  } else {
    $p = $Config.PSObject.Properties['sratools_image']
    if ($null -ne $p) { $img = $p.Value }
  }
}

if (-not $img) { $img = "getwilds/sra-tools:3.1.1" }
Write-Host "[SRA] Using image: $img"



$threads = 8
$dada2Prop = $Config.PSObject.Properties['dada2']
if ($null -ne $dada2Prop) {
  $dada2 = $dada2Prop.Value
  $ntProp = $dada2.PSObject.Properties['n_threads']
  if ($null -ne $ntProp -and [int]$ntProp.Value -gt 0) {
    $threads = [int]$ntProp.Value
  }
}


  $fastqDir = Join-Path $ProjectRoot "fastq"
  $sraCache = Join-Path $ProjectRoot "sra_cache"
  $tmpDir   = Join-Path $ProjectRoot "tmp_fastq"

  New-Item -ItemType Directory -Force -Path $fastqDir,$sraCache,$tmpDir | Out-Null

  $rows = Import-Csv $SamplesCsv
  if ($rows.Count -eq 0) { throw "CSV vide: $SamplesCsv" }

  # Vérifier colonnes minimales
  $cols = $rows[0].PSObject.Properties.Name
  if (-not ($cols -contains "run_accession")) { throw "CSV doit contenir la colonne: run_accession" }
  if (-not ($cols -contains "sample_id"))     { throw "CSV doit contenir la colonne: sample_id" }

  $mount = Get-ProjectMountArg $ProjectRoot

  foreach ($r in $rows) {
    $run = ($r.run_accession ?? "").Trim()
    $sid = ($r.sample_id ?? "").Trim()

    if (-not $run) { throw "Ligne CSV sans run_accession (SRR...)" }
    if (-not $sid) { throw "Ligne CSV sans sample_id" }

    $outR1 = Join-Path $fastqDir ("{0}_R1.fastq.gz" -f $sid)
    $outR2 = Join-Path $fastqDir ("{0}_R2.fastq.gz" -f $sid)

    if ((Test-Path $outR1) -and (Test-Path $outR2)) {
      Write-Host "[SRA] Skip $sid ($run) : FASTQ déjà présents."
      continue
    }

    Write-Host "[SRA] $sid <= $run"

    # TOUT le bash dans une seule string (sinon PowerShell essaie de parser)
    # Bash script: here-string NON expansible + injection via -f
$bash = @'
set -e

mkdir -p /data/sra_cache /data/tmp_fastq /data/fastq

RUN="{0}"
SID="{1}"
THREADS="{2}"

echo "[SRA] prefetch $RUN"
prefetch "$RUN" --output-directory /data/sra_cache

# Forcer fasterq-dump à utiliser le fichier local (évite les soucis S3)
SRAFILE=$(find /data/sra_cache -maxdepth 6 -type f \( \
  -name "$RUN.sra" -o -name "$RUN.sralite" -o -name "$RUN.snf" -o -name "$RUN.sra.*" \
\) | head -n 1)

echo "[SRA] local file: $SRAFILE"
test -n "$SRAFILE"

ok=0
for a in 1 2 3; do
  echo "[SRA] fasterq-dump attempt $a for $RUN"
  rm -f /data/tmp_fastq/"$RUN"_1.fastq /data/tmp_fastq/"$RUN"_2.fastq || true
if fasterq-dump "$SRAFILE" --split-files --threads "$THREADS" --outdir /data/tmp_fastq ; then
    ok=1
    break
  fi
  sleep 10
done

if [ "$ok" -ne 1 ]; then
  echo "[SRA] ERROR: fasterq-dump failed after retries for $RUN" >&2
  exit 3
fi

test -f /data/tmp_fastq/"$RUN"_1.fastq
test -f /data/tmp_fastq/"$RUN"_2.fastq

gzip -c /data/tmp_fastq/"$RUN"_1.fastq > /data/fastq/"$SID"_R1.fastq.gz
gzip -c /data/tmp_fastq/"$RUN"_2.fastq > /data/fastq/"$SID"_R2.fastq.gz

rm -f /data/tmp_fastq/"$RUN"_1.fastq /data/tmp_fastq/"$RUN"_2.fastq
'@ -f $run, $sid, $threads

if (-not $img) { throw "[SRA] Image docker sra-tools vide. Vérifie config/pipeline.json (sratools_image)." }

# Construire les arguments Docker de façon robuste
$dockerArgs = @(
  "run","--rm",
  "-v", "$mount",
  "$img",
  "bash","-lc", "$bash"
)

Write-Host ("[INFO] CMD: docker " + ($dockerArgs -join " "))
& docker @dockerArgs
if ($LASTEXITCODE -ne 0) {
  throw "docker run a échoué (exit=$LASTEXITCODE)"
}


    if (-not (Test-Path $outR1) -or -not (Test-Path $outR2)) {
      throw "Téléchargement OK mais FASTQ renommés introuvables pour $sid ($run). Vérifie sra-tools."
    }
  }

  Write-Host "[SRA] Terminé. FASTQ: $fastqDir"
}
