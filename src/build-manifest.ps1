function Build-Qiime2Manifest {
  param(
    [Parameter(Mandatory=$true)][string]$SamplesCsv,
    [Parameter(Mandatory=$true)][string]$OutManifestTsv
  )

  Assert-PathExists $SamplesCsv "samples.csv introuvable"
  $rows = Import-Csv $SamplesCsv

  $lines = @()
  $lines += "sample-id`tforward-absolute-filepath`treverse-absolute-filepath"
  foreach ($r in $rows) {
    if (-not $r.sample_id) { throw "sample_id manquant dans $SamplesCsv" }
    if (-not $r.forward_file -or -not $r.reverse_file) { throw "forward_file/reverse_file manquants pour $($r.sample_id)" }

    $f = "/data/fastq/$($r.forward_file)"
    $rv = "/data/fastq/$($r.reverse_file)"
    $lines += "$($r.sample_id)`t$f`t$rv"
  }

  Ensure-Dir (Split-Path $OutManifestTsv)
  Set-Content -Path $OutManifestTsv -Value $lines -Encoding UTF8
  Write-Info "Manifest QIIME2: $OutManifestTsv"
}

function Build-Qiime2MetadataTsv {
  param(
    [Parameter(Mandatory=$true)][string]$SamplesCsv,
    [Parameter(Mandatory=$true)][string]$OutTsv
  )

  if (-not (Test-Path $SamplesCsv)) { throw "SamplesCsv introuvable: $SamplesCsv" }

  $rows = Import-Csv $SamplesCsv
  if (-not $rows -or $rows.Count -eq 0) { throw "CSV vide: $SamplesCsv" }

  $cols = $rows[0].PSObject.Properties.Name
  if (-not ($cols -contains 'sample_id')) { throw "CSV doit contenir la colonne: sample_id" }

  # QIIME2: le header de la 1ère colonne définit l'ID (doit être sample-id / sampleid / #SampleID ...)
  $meta = foreach ($r in $rows) {
    $o = [ordered]@{}
    $o['sample-id'] = $r.sample_id
    foreach ($c in $r.PSObject.Properties.Name) {
      if ($c -eq 'sample_id') { continue }
      $o[$c] = $r.$c
    }
    [pscustomobject]$o
  }

  $dir = Split-Path -Parent $OutTsv
  if ($dir -and -not (Test-Path $dir)) { New-Item -ItemType Directory -Force -Path $dir | Out-Null }

  $tsvLines = $meta | ConvertTo-Csv -Delimiter "`t" -NoTypeInformation
  Set-Content -Path $OutTsv -Value $tsvLines -Encoding UTF8

  if (-not (Test-Path $OutTsv)) { throw "Échec écriture metadata TSV: $OutTsv" }
}
