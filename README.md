# OMPP-16S

Pipeline automatisé **lancé depuis PowerShell** pour l'analyse du microbiome 16S en contexte SARS-CoV-2 :

**SRA/FASTQ → QC (FastQC/MultiQC) → QIIME2 → DADA2 → Taxonomie → Exports → Stats R (phyloseq / vegan)**

---

## Prérequis

| Outil | Version recommandée |
|---|---|
| PowerShell | 7+ (`pwsh`) |
| Docker Desktop | WSL2 activé, partage de disque activé |
| Connexion Internet | Téléchargement SRA + images Docker |
| Espace disque | > 50 Go (FASTQ + artefacts QIIME2) |

> **Classifier QIIME2 (non inclus dans ce dépôt)**
> Le pipeline requiert un classifier pré-entraîné (ex : SILVA 138 515F/806R).
> Téléchargez-le depuis [QIIME2 Data Resources](https://docs.qiime2.org/2024.10/data-resources/) et placez-le à :
> ```
> ref/classifier.qza
> ```
> Ce fichier est exclu du dépôt via `.gitignore` car il dépasse les limites de taille de GitHub (> 1 Go).

---

## Entrée

Vous pouvez fournir **un Excel** ou un **CSV** :

### Option 1 (recommandée) : Excel
Votre fichier Excel doit contenir au minimum ces 4 colonnes (dans cet ordre si pas d'en-têtes) :

| run_accession | site | sex | status |
|---|---|---|---|
| SRR... | Port / Sp / Mock | M / F | Hea / Peri / Mock |

```powershell
pwsh ./run.ps1 -InputXlsx inputs/echantillons_renomes.xlsx
```

### Option 2 : CSV
Si vous avez déjà `inputs/samples.csv` :
```powershell
pwsh ./run.ps1 -InputCsv inputs/samples.csv
```

---

## Lancer le pipeline

```powershell
# Commande complète (Excel → tout le pipeline)
pwsh ./run.ps1 -InputXlsx inputs/echantillons_renomes.xlsx

# Reprendre à partir de QIIME2 (FASTQ déjà téléchargés)
pwsh ./run.ps1 -StartFrom qiime2

# Sans stats R
pwsh ./run.ps1 -SkipR

# Sans QC (FastQC/MultiQC)
pwsh ./run.ps1 -SkipQC

# Déjà un CSV
pwsh ./run.ps1 -InputCsv inputs/samples.csv
```

---

## Structure du pipeline

```
Étape 0  Conversion Excel → samples.csv       (si -InputXlsx)
Étape 1  Téléchargement FASTQ via SRA
Étape 2  Génération manifest QIIME2
Étape 3  QC : FastQC + MultiQC                (sauf -SkipQC)
         AUTO-TRIM : calcul trim/trunc depuis FastQC (si activé)
Étape 4  QIIME2 :
           - Import + demux
           - DADA2 denoise-paired
           - Taxonomie (classify-sklearn)
           - Arbre phylogénétique (MAFFT + FastTree)
           - Core metrics (diversité, raréfaction auto)
           - Export TSV pour R (feature-table, relfreq L2/L6/L7)
Étape 5  Stats R (phyloseq + vegan) :
           - Diversité alpha (Observed, Shannon, Simpson)
           - Diversité bêta (Bray-Curtis, PCoA, PERMANOVA)
           - Barplots taxonomiques (Phylum, Genre)
```

---

## Sorties

```
results/
  qc/
    fastqc/               FastQC par échantillon
    multiqc/              multiqc_report.html
  exports/
    feature-table.tsv     Table OTU/ASV (TSV)
    taxonomy/             taxonomy.tsv
    relfreq_L2.tsv        Phylum (fréquences relatives)
    relfreq_L6.tsv        Genre  (fréquences relatives)
    relfreq_L7.tsv        Espèce (fréquences relatives)
  r/
    alpha_diversity.csv
    permanova_group4_sex.txt
  figures/
    alpha_diversity_boxplots.png
    alpha_diversity_boxplots_by_sex.png
    beta_pcoa_bray.png
    taxa_barplot_phylum.png
    taxa_barplot_genus.png

qiime2/
  demux.qzv
  denoising-stats.qzv
  table.qzv
  taxa-barplots.qzv
  core-metrics/

logs/
  run_YYYYMMDD_HHMMSS.log
```

---

## AUTO-TRIM (Option B)

Si `auto_trim.enabled = true` dans `config/pipeline.json`, le pipeline :
1. Lance FastQC
2. Lit les fichiers `results/qc/fastqc/*_fastqc.zip`
3. Calcule automatiquement `trim_left` et `trunc_len` (Q20, Lower Quartile)
4. Applique un contrôle d'overlap (amplicon V1–V3, 510 bp + 25 bp min)

Pour désactiver : mettre `"enabled": false` dans `config/pipeline.json`.

---

## Configuration (`config/pipeline.json`)

```json
{
  "qiime2_image": "quay.io/qiime2/amplicon:2024.10",
  "r_image":      "bioconductor/bioconductor_docker:RELEASE_3_20",
  "dada2": {
    "trim_left_f": 0,   "trim_left_r": 0,
    "trunc_len_f": 0,   "trunc_len_r": 0,
    "max_ee_f": 2,      "max_ee_r": 2,
    "trunc_q": 2,       "n_threads": 0
  },
  "taxonomy": { "classifier_qza": "ref/classifier.qza" },
  "diversity": { "sampling_depth": "auto", "percentile_if_auto": 10 },
  "auto_trim": { "enabled": true, "qmin": 20, ... }
}
```

`"n_threads": 0` = DADA2 utilise tous les cœurs disponibles.  
`"sampling_depth": "auto"` = profondeur calculée au 10e percentile des read counts.

---

## Smoke test avant utilisation

Test rapide sur 5 échantillons pour vérifier l'installation :

```powershell
# Générer un CSV de 5 échantillons
Import-Csv inputs/samples.csv | Select-Object -First 5 |
  Export-Csv inputs/samples_smoke.csv -NoTypeInformation

# Lancer le pipeline complet sur 5 échantillons
pwsh ./run.ps1 -InputCsv inputs/samples_smoke.csv
```

Vérifiez que ces fichiers sont bien générés :
- `results/qc/multiqc/multiqc_report.html`
- `qiime2/demux.qzv`, `qiime2/denoising-stats.qzv`, `qiime2/taxa-barplots.qzv`
- `results/exports/feature-table.tsv`
- `results/figures/alpha_diversity_boxplots.png`
- `results/r/_DONE.txt`

---

## Notes importantes pour GitHub

- Le dossier `ref/` (classifier) n'est **pas inclus** dans ce dépôt (trop volumineux, > 1 Go).
- Les dossiers `results/`, `qiime2/`, `logs/`, `fastq/`, `sra_cache/` sont exclus par `.gitignore`.
- Le fichier `scripts/__pycache__/` est exclu automatiquement.
- Les fichiers `.bak_*` dans `src/` sont des backups locaux ; ils peuvent être supprimés sans risque.

---

## Packages R utilisés

| Package | Source |
|---|---|
| `tidyverse` | CRAN |
| `vegan` | CRAN |
| `phyloseq` | Bioconductor |

Tous installés automatiquement au premier lancement dans `r_lib/` (volume persistant Docker).
