function Convert-InputToSamplesCsv {
  param(
    [Parameter(Mandatory=$true)][string]$InputXlsxRel,   # ex: inputs/echantillons_renomes.xlsx
    [Parameter(Mandatory=$true)][string]$OutCsvRel,      # ex: inputs/samples.csv
    [Parameter(Mandatory=$true)]$Config
  )

  $projectRoot = Get-ProjectRoot
  Assert-PathExists (Join-Path $projectRoot $InputXlsxRel) "Input Excel introuvable"
  $toolsImage = "python:3.11"
  $mount = Get-MountArg $projectRoot

  $excludeMock = $false
  if ($Config.filters.exclude_mock -eq $true) { $excludeMock = $true }

  $inPosix  = ($InputXlsxRel -replace '\\','/')
  $outPosix = ($OutCsvRel  -replace '\\','/')

  $cmd = @"
set -e
python -V
pip -q install pandas openpyxl >/dev/null
python /data/scripts/convert_input_to_samples.py --input /data/$inPosix --out /data/$outPosix $(if($excludeMock){"--exclude-mock"}else{""})
"@

  Invoke-Checked "docker" @("run","--rm","-v",$mount,$toolsImage,"bash","-lc",$cmd)
}
