function Invoke-QC {
  param(
    [Parameter(Mandatory=$true)]$Config
  )

  $projectRoot = Get-ProjectRoot
  $mount = Get-MountArg $projectRoot

  Ensure-Dir (Join-Path $projectRoot "results/qc/fastqc")
  Ensure-Dir (Join-Path $projectRoot "results/qc/multiqc")

  $fastqc = $Config.fastqc_image
  $multiqc = $Config.multiqc_image

  Invoke-Checked "docker" @("run","--rm","-v",$mount,$fastqc,
    "bash","-lc","fastqc -q -o /data/results/qc/fastqc /data/fastq/*.fastq*"
  )

  Invoke-Checked "docker" @("run","--rm","-v",$mount,$multiqc,
    "bash","-lc","multiqc -q /data/results/qc/fastqc -o /data/results/qc/multiqc"
  )
}
