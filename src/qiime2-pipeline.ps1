function Resolve-SamplingDepth {
  param(
    [Parameter(Mandatory=$true)]$Config
  )

  $projectRoot = Get-ProjectRoot
  $mode = $Config.diversity.sampling_depth
  if ($mode -ne "auto") { return [int]$mode }

  $p = [int]$Config.diversity.percentile_if_auto
  $summaryPath = Join-Path $projectRoot "results/exports/table/summary.txt"
  Assert-PathExists $summaryPath "biom summary introuvable pour auto depth"

  $lines = Get-Content $summaryPath
  $counts = @()
  foreach ($l in $lines) {
    if ($l -match "Count:\s+(\d+)") { $counts += [int]$Matches[1] }
  }
  if ($counts.Count -lt 4) {
    foreach ($l in $lines) { if ($l -match "Min:\s+(\d+)") { return [int]$Matches[1] } }
    throw "Impossible d'extraire les counts depuis biom summary."
  }

  $sorted = $counts | Sort-Object
  $idx = [math]::Floor(($p/100) * ($sorted.Count - 1))
  $depth = $sorted[$idx]
  if ($depth -lt 1) { $depth = 1 }
  return $depth
}

function Invoke-Qiime2Pipeline {
  param(
    [Parameter(Mandatory=$true)]$Config
  )

  $projectRoot = Get-ProjectRoot
  $mount = Get-MountArg $projectRoot
  $img = $Config.qiime2_image
  $d = $Config.dada2
  $classifier = $Config.taxonomy.classifier_qza
  Assert-PathExists (Join-Path $projectRoot $classifier) "Classifier introuvable (ref/classifier.qza)"

  Ensure-Dir (Join-Path $projectRoot "qiime2")
  Ensure-Dir (Join-Path $projectRoot "results/exports")

  # Import + demux summarize
  Invoke-Checked "docker" @("run","--rm","-v",$mount,$img,"bash","-lc",@"
set -e
source /opt/conda/etc/profile.d/conda.sh
conda activate qiime2-amplicon-2024.10
qiime tools import \
  --type 'SampleData[PairedEndSequencesWithQuality]' \
  --input-path /data/qiime2/manifest.tsv \
  --output-path /data/qiime2/demux.qza \
  --input-format PairedEndFastqManifestPhred33V2

qiime demux summarize \
  --i-data /data/qiime2/demux.qza \
  --o-visualization /data/qiime2/demux.qzv
"@)

  # DADA2
  Invoke-Checked "docker" @("run","--rm","-v",$mount,$img,"bash","-lc",@"
set -e
source /opt/conda/etc/profile.d/conda.sh
conda activate qiime2-amplicon-2024.10
qiime dada2 denoise-paired \
  --i-demultiplexed-seqs /data/qiime2/demux.qza \
  --p-trim-left-f $($d.trim_left_f) \
  --p-trim-left-r $($d.trim_left_r) \
  --p-trunc-len-f $($d.trunc_len_f) \
  --p-trunc-len-r $($d.trunc_len_r) \
  --p-max-ee-f $($d.max_ee_f) \
  --p-max-ee-r $($d.max_ee_r) \
  --p-trunc-q $($d.trunc_q) \
  --p-n-threads $($d.n_threads) \
  --o-table /data/qiime2/table.qza \
  --o-representative-sequences /data/qiime2/rep-seqs.qza \
  --o-denoising-stats /data/qiime2/denoising-stats.qza

qiime feature-table summarize \
  --i-table /data/qiime2/table.qza \
  --m-sample-metadata-file /data/inputs/metadata.tsv \
  --o-visualization /data/qiime2/table.qzv

qiime metadata tabulate \
  --m-input-file /data/qiime2/denoising-stats.qza \
  --o-visualization /data/qiime2/denoising-stats.qzv
"@)

  # Taxonomy + barplot
  Invoke-Checked "docker" @("run","--rm","-v",$mount,$img,"bash","-lc",@"
set -e
source /opt/conda/etc/profile.d/conda.sh
conda activate qiime2-amplicon-2024.10
qiime feature-classifier classify-sklearn \
  --i-classifier /data/$classifier \
  --i-reads /data/qiime2/rep-seqs.qza \
  --o-classification /data/qiime2/taxonomy.qza

qiime taxa barplot \
  --i-table /data/qiime2/table.qza \
  --i-taxonomy /data/qiime2/taxonomy.qza \
  --m-metadata-file /data/inputs/metadata.tsv \
  --o-visualization /data/qiime2/taxa-barplots.qzv
"@)

  # Tree
  Invoke-Checked "docker" @("run","--rm","-v",$mount,$img,"bash","-lc",@"
set -e
source /opt/conda/etc/profile.d/conda.sh
conda activate qiime2-amplicon-2024.10
qiime phylogeny align-to-tree-mafft-fasttree \
  --i-sequences /data/qiime2/rep-seqs.qza \
  --o-alignment /data/qiime2/aligned-rep-seqs.qza \
  --o-masked-alignment /data/qiime2/masked-aligned-rep-seqs.qza \
  --o-tree /data/qiime2/unrooted-tree.qza \
  --o-rooted-tree /data/qiime2/rooted-tree.qza
"@)

  # Export table summary to pick sampling depth
  Invoke-Checked "docker" @("run","--rm","-v",$mount,$img,"bash","-lc",@"
set -e
source /opt/conda/etc/profile.d/conda.sh
conda activate qiime2-amplicon-2024.10
rm -rf /data/results/exports/table
mkdir -p /data/results/exports/table
qiime tools export --input-path /data/qiime2/table.qza --output-path /data/results/exports/table
biom summarize-table -i /data/results/exports/table/feature-table.biom -o /data/results/exports/table/summary.txt
"@)

  $depth = Resolve-SamplingDepth -Config $Config
  Write-Info "Sampling depth = $depth"

  Invoke-Checked "docker" @("run","--rm","-v",$mount,$img,"bash","-lc",@"
set -e
source /opt/conda/etc/profile.d/conda.sh
conda activate qiime2-amplicon-2024.10
# IMPORTANT: QIIME2 refuses to write into an existing output-dir.
# Delete it but do NOT recreate it; QIIME2 will create it.
rm -rf /data/qiime2/core-metrics
qiime diversity core-metrics-phylogenetic \
  --i-phylogeny /data/qiime2/rooted-tree.qza \
  --i-table /data/qiime2/table.qza \
  --p-sampling-depth $depth \
  --m-metadata-file /data/inputs/metadata.tsv \
  --output-dir /data/qiime2/core-metrics
"@)

  # Exports TSV for R
  Invoke-Checked "docker" @("run","--rm","-v",$mount,$img,"bash","-lc",@'
set -e
source /opt/conda/etc/profile.d/conda.sh
conda activate qiime2-amplicon-2024.10
mkdir -p /data/results/exports

qiime tools export --input-path /data/qiime2/taxonomy.qza --output-path /data/results/exports/taxonomy
qiime tools export --input-path /data/qiime2/table.qza --output-path /data/results/exports/table
biom convert -i /data/results/exports/table/feature-table.biom -o /data/results/exports/feature-table.tsv --to-tsv

	for L in 2 6 7; do
	  qiime taxa collapse --i-table /data/qiime2/table.qza --i-taxonomy /data/qiime2/taxonomy.qza --p-level $L --o-collapsed-table /data/qiime2/table_L${L}.qza
	  qiime feature-table relative-frequency --i-table /data/qiime2/table_L${L}.qza --o-relative-frequency-table /data/qiime2/relfreq_L${L}.qza
	  qiime tools export --input-path /data/qiime2/relfreq_L${L}.qza --output-path /data/results/exports/relfreq_L${L}
	  biom convert -i /data/results/exports/relfreq_L${L}/feature-table.biom -o /data/results/exports/relfreq_L${L}.tsv --to-tsv
done
'@)
}
