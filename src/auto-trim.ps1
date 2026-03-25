Add-Type -AssemblyName System.IO.Compression.FileSystem

function Get-FastqcDataLines {
  param([Parameter(Mandatory=$true)][string]$ZipPath)
  $zip = [System.IO.Compression.ZipFile]::OpenRead($ZipPath)
  try {
    $entry = $zip.Entries | Where-Object { $_.FullName -match 'fastqc_data\.txt$' } | Select-Object -First 1
    if (-not $entry) { throw "fastqc_data.txt introuvable dans $ZipPath" }
    $sr = New-Object System.IO.StreamReader($entry.Open())
    $lines = @()
    while (-not $sr.EndOfStream) { $lines += $sr.ReadLine() }
    $sr.Close()
    return $lines
  } finally {
    $zip.Dispose()
  }
}

function Get-FastqcQualityBounds {
  param(
    [Parameter(Mandatory=$true)][string]$FastqcZip,
    [int]$Qmin = 20,
    [ValidateSet("LowerQuartile","P10")][string]$Metric = "LowerQuartile",
    [int]$Window = 3
  )

  $lines = Get-FastqcDataLines -ZipPath $FastqcZip

  # 1) Début du module (tolérant: pass/warn/fail)
  $startLine = -1
  for ($i=0; $i -lt $lines.Count; $i++) {
    if ($lines[$i] -match '^\s*>>\s*Per base sequence quality\b') { $startLine = $i; break }
  }
  if ($startLine -lt 0) {
    throw "Module 'Per base sequence quality' introuvable dans $FastqcZip"
  }

  # 2) Fin du module
  $endLine = -1
  for ($j=$startLine+1; $j -lt $lines.Count; $j++) {
    if ($lines[$j] -match '^\s*>>END_MODULE\b') { $endLine = $j; break }
  }
  if ($endLine -lt 0) {
    throw "END_MODULE introuvable dans $FastqcZip"
  }

  # 3) Bloc du module
  $block = $lines[($startLine+1)..($endLine-1)] | Where-Object { $_ -and ($_ -notmatch '^\s*>>') }
  if ($block.Count -lt 3) {
    return [pscustomobject]@{ trim_left = 0; trunc_len = 0; max_len = 0 }
  }

  # 4) Header + data rows
  $headerLine = ($block | Select-Object -First 1).Trim().TrimStart('#')
  $header = $headerLine -split "`t"
  $rows   = $block | Select-Object -Skip 1 | Where-Object { $_ -and ($_ -notmatch '^\s*#') }

  $idxBase = [Array]::IndexOf($header, "Base")
  $idxLQ   = [Array]::IndexOf($header, "Lower Quartile")
  $idxP10  = [Array]::IndexOf($header, "10th Percentile")
  if ($idxBase -lt 0 -or $idxLQ -lt 0 -or $idxP10 -lt 0) {
    throw "Colonnes FastQC attendues non trouvées dans $FastqcZip. Header: $($header -join ', ')"
  }

  # 5) Positions bonnes (>= Qmin)
  $goodPos = @()
  foreach ($r in $rows) {
    $c = $r -split "`t"
    $needIdx = [Math]::Max($idxBase, [Math]::Max($idxLQ, $idxP10))
    if ($c.Count -le $needIdx) { continue }

    $baseStr = $c[$idxBase]
    $pos = if ($baseStr -match '^\d+\-\d+$') { [int]($baseStr.Split('-')[1]) } else { [int]$baseStr }

    $q = if ($Metric -eq "LowerQuartile") { [double]$c[$idxLQ] } else { [double]$c[$idxP10] }
    if ($q -ge $Qmin) { $goodPos += $pos }
  }

  if ($goodPos.Count -lt 5) {
    return [pscustomobject]@{ trim_left = 0; trunc_len = 0; max_len = 0 }
  }

  $goodPos = $goodPos | Sort-Object

  # trim_left : première position qui démarre une séquence de $Window positions consécutives
  $trim = 0
  for ($i=0; $i -le $goodPos.Count-$Window; $i++) {
    $ok = $true
    for ($k=1; $k -lt $Window; $k++) {
      if ($goodPos[$i+$k] -ne ($goodPos[$i] + $k)) { $ok = $false; break }
    }
    if ($ok) { $trim = $goodPos[$i] - 1; break }
  }
  if ($trim -lt 0) { $trim = 0 }

  $trunc = $goodPos[-1]
  return [pscustomobject]@{ trim_left = [int]$trim; trunc_len = [int]$trunc; max_len = [int]$trunc }
}

function Suggest-Dada2ParamsFromFastqcDir {
  param(
    [Parameter(Mandatory=$true)][string]$FastqcDir,
    [int]$Qmin = 20,
    [ValidateSet("LowerQuartile","P10")][string]$Metric = "LowerQuartile",
    [int]$AcrossSamplesPercentile = 20
  )

  if (-not (Test-Path $FastqcDir)) { throw "FastQC dir introuvable: $FastqcDir" }

  $zips = Get-ChildItem $FastqcDir -Filter "*_fastqc.zip" | Select-Object -ExpandProperty FullName
  if ($zips.Count -lt 2) { throw "Pas assez de fichiers FastQC zip dans $FastqcDir" }

  $r1 = $zips | Where-Object { $_ -match '(_R1_|_1_)' }
  $r2 = $zips | Where-Object { $_ -match '(_R2_|_2_)' }

  if ($r1.Count -eq 0 -or $r2.Count -eq 0) {
    throw "Impossible de séparer R1/R2. Vérifie le naming des fichiers FASTQ (doit contenir _R1_/_R2_ ou _1_/_2_)."
  }

  $getPerc = {
    param($arr, $p)
    if ($arr.Count -eq 0) { return 0 }
    $s = $arr | Sort-Object
    $idx = [math]::Floor(($p/100) * ($s.Count - 1))
    return [int]$s[$idx]
  }

  $t1=@(); $l1=@(); $m1=@()
  foreach ($z in $r1) {
    $b = Get-FastqcQualityBounds -FastqcZip $z -Qmin $Qmin -Metric $Metric
    $t1 += $b.trim_left; $l1 += $b.trunc_len; $m1 += $b.max_len
  }

  $t2=@(); $l2=@(); $m2=@()
  foreach ($z in $r2) {
    $b = Get-FastqcQualityBounds -FastqcZip $z -Qmin $Qmin -Metric $Metric
    $t2 += $b.trim_left; $l2 += $b.trunc_len; $m2 += $b.max_len
  }

  return [pscustomobject]@{
    trim_left_f = & $getPerc $t1 80
    trim_left_r = & $getPerc $t2 80
    trunc_len_f = & $getPerc $l1 $AcrossSamplesPercentile
    trunc_len_r = & $getPerc $l2 $AcrossSamplesPercentile
    max_len_f   = & $getPerc $m1 90
    max_len_r   = & $getPerc $m2 90
  }
}

function Enforce-OverlapCheck {
  param(
    [Parameter(Mandatory=$true)]$Auto,
    [Parameter(Mandatory=$true)][int]$ExpectedAmpliconBp,
    [Parameter(Mandatory=$true)][int]$MinOverlapBp,
    [int]$MaxLenHint = 301
  )

  $need = $ExpectedAmpliconBp + $MinOverlapBp
  $sum  = [int]$Auto.trunc_len_f + [int]$Auto.trunc_len_r

  if ($Auto.trunc_len_f -le 0 -or $Auto.trunc_len_r -le 0) { return $Auto }
  if ($sum -ge $need) { return $Auto }

  $maxF = if ($Auto.max_len_f -gt 0) { [int]$Auto.max_len_f } else { $MaxLenHint }
  $maxR = if ($Auto.max_len_r -gt 0) { [int]$Auto.max_len_r } else { $MaxLenHint }

  $delta = $need - $sum

  # try to add half/half within max lengths
  $newF = [Math]::Min($maxF, [int]$Auto.trunc_len_f + [Math]::Ceiling($delta/2))
  $newR = [Math]::Min($maxR, $need - $newF)

  $Auto.trunc_len_f = [int]$newF
  $Auto.trunc_len_r = [int]$newR
  return $Auto
}