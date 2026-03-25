suppressPackageStartupMessages({
  library(tidyverse)
  library(vegan)
  library(phyloseq)
})

# ------------------------------------------------------------
# Paths / outputs
# ------------------------------------------------------------
base <- Sys.getenv("PROJECT_ROOT", "/data")
setwd(base)

dir.create("results/r",       recursive = TRUE, showWarnings = FALSE)
dir.create("results/figures", recursive = TRUE, showWarnings = FALSE)

# ------------------------------------------------------------
# Helpers
# ------------------------------------------------------------
stop_if_missing <- function(path) {
  if (!file.exists(path)) stop("Missing file: ", path)
}

read_qiime2_metadata <- function() {
  tsv <- "inputs/metadata.tsv"
  csv <- "inputs/samples.csv"

  if (file.exists(tsv)) {
    meta_raw <- read.delim(
      tsv, sep = "\t", check.names = FALSE, stringsAsFactors = FALSE,
      comment.char = "", quote = ""
    )
    if (ncol(meta_raw) < 1) stop("metadata.tsv: no columns")

    idcol <- colnames(meta_raw)[1]
    meta <- meta_raw %>%
      mutate(sample_id = as.character(.data[[idcol]])) %>%
      select(-all_of(idcol))
  } else if (file.exists(csv)) {
    meta <- read.csv(csv, stringsAsFactors = FALSE, check.names = FALSE)
    if (!("sample_id" %in% colnames(meta))) {
      if ("sample-id" %in% colnames(meta)) meta$sample_id <- meta[["sample-id"]]
    }
    meta$sample_id <- as.character(meta$sample_id)
  } else {
    stop("No metadata found: inputs/metadata.tsv or inputs/samples.csv")
  }

  if (!("sample_id" %in% colnames(meta)))
    stop("Metadata must contain sample_id (or first column in metadata.tsv)")

  meta <- meta %>% filter(!is.na(sample_id), sample_id != "")
  if (any(duplicated(meta$sample_id)))
    meta <- meta %>% group_by(sample_id) %>% slice(1) %>% ungroup()

  # ---- group / group4 ----
  if (!("group" %in% colnames(meta))) {
    if ("group4" %in% colnames(meta)) {
      meta$group <- meta$group4
    } else if (all(c("site", "status") %in% colnames(meta))) {
      meta$group <- paste0(tolower(meta$site), "-", tolower(meta$status))
    } else if ("status" %in% colnames(meta)) {
      meta$group <- meta$status
    } else {
      meta$group <- "all"
    }
  }
  meta$group <- as.character(meta$group)

  if (!("group4" %in% colnames(meta))) {
    if (all(c("site", "status") %in% colnames(meta))) {
      meta$group4 <- paste0(tolower(meta$site), "-", tolower(meta$status))
    } else {
      meta$group4 <- meta$group
    }
  }
  meta$group4 <- as.character(meta$group4)

  # ---- sex / sex_norm ----
  if (!("sex_norm" %in% colnames(meta))) {
    meta$sex_norm <- if ("sex" %in% colnames(meta)) as.character(meta$sex) else NA_character_
  }
  meta$sex_norm <- toupper(as.character(meta$sex_norm))
  meta$sex_norm[meta$sex_norm %in% c("MALE",   "MASCULIN", "HOMME")] <- "M"
  meta$sex_norm[meta$sex_norm %in% c("FEMALE", "FEMININ",  "FEMME")] <- "F"
  meta$sex_norm[meta$sex_norm == "" | is.na(meta$sex_norm)]           <- "NA"
  meta$sex_norm[!(meta$sex_norm %in% c("M", "F", "NA"))]              <- "NA"

  # ---- group8 (group4 + sex) ----
  if (!("group8" %in% colnames(meta)))
    meta$group8 <- paste0(meta$group4, "-", meta$sex_norm)
  meta$group8 <- as.character(meta$group8)

  meta
}

read_biom_tsv <- function(path) {
  stop_if_missing(path)
  first  <- readLines(path, n = 1, warn = FALSE)
  skip_n <- if (length(first) == 1 && grepl("^#\\s*Constructed", first)) 1 else 0

  x <- read.delim(
    path, sep = "\t", check.names = FALSE, stringsAsFactors = FALSE,
    comment.char = "", quote = "", skip = skip_n
  )
  rownames(x) <- x[[1]]
  x <- x[, -1, drop = FALSE]

  tax_cols <- intersect(colnames(x), c("taxonomy", "Taxonomy", "Consensus Lineage"))
  if (length(tax_cols) > 0) x <- x[, setdiff(colnames(x), tax_cols), drop = FALSE]

  x
}

safe_ggsave <- function(path, plot, w, h) {
  tryCatch(
    ggsave(path, plot, width = w, height = h, dpi = 200),
    error = function(e) warning("safe_ggsave failed for ", path, ": ", conditionMessage(e))
  )
}

# ------------------------------------------------------------
# Load metadata + feature table
# ------------------------------------------------------------
meta <- read_qiime2_metadata()

ft_path <- "results/exports/feature-table.tsv"
stop_if_missing(ft_path)
ft <- read_biom_tsv(ft_path)

# Align samples
common <- intersect(colnames(ft), meta$sample_id)
if (length(common) < 2)
  stop("Not enough common samples between feature-table and metadata. common=", length(common))

ft   <- ft[, common, drop = FALSE]
meta <- meta %>% filter(sample_id %in% common)

# FIX: Remove all-zero features (prevents crashes in estimate_richness / vegdist)
ft <- ft[rowSums(ft) > 0, , drop = FALSE]

# FIX: Remove zero-sum samples (no reads left after filtering)
zero_cols <- colSums(ft) == 0
if (any(zero_cols)) {
  warning("Removing ", sum(zero_cols), " sample(s) with zero reads: ",
          paste(colnames(ft)[zero_cols], collapse = ", "))
  ft   <- ft[, !zero_cols, drop = FALSE]
  meta <- meta %>% filter(sample_id %in% colnames(ft))
}

# Build phyloseq object
# FIX: column_to_rownames requires unique non-NA identifiers; deduplicate once more
# after all sample filtering is done.
otu    <- otu_table(as.matrix(ft), taxa_are_rows = TRUE)
meta_ps <- meta %>%
  filter(!is.na(sample_id), sample_id != "") %>%
  distinct(sample_id, .keep_all = TRUE) %>%
  column_to_rownames("sample_id")
smeta  <- sample_data(meta_ps)
ps     <- phyloseq(otu, smeta)

# ------------------------------------------------------------
# Alpha diversity
# ------------------------------------------------------------
# FIX: suppress non-fatal singleton warnings from estimate_richness
alpha <- suppressWarnings(
  estimate_richness(ps, measures = c("Observed", "Shannon", "Simpson"))
) %>%
  rownames_to_column("sample_id") %>%
  left_join(meta, by = "sample_id")

write.csv(alpha, "results/r/alpha_diversity.csv", row.names = FALSE)

alpha_long <- alpha %>%
  pivot_longer(cols = c(Observed, Shannon, Simpson),
               names_to = "metric", values_to = "value")

p_alpha <- ggplot(alpha_long, aes(x = group4, y = value)) +
  geom_boxplot(outlier.shape = NA) +
  geom_jitter(width = 0.15, alpha = 0.6) +
  facet_wrap(~metric, scales = "free_y") +
  theme_bw() +
  theme(axis.text.x = element_text(angle = 35, hjust = 1)) +
  labs(title = "Alpha diversity by group4", x = "group4", y = "value")

safe_ggsave("results/figures/alpha_diversity_boxplots.png", p_alpha, 10, 5)

# FIX: only plot sex facet when sex_norm has at least one informative (non-NA) level
sex_levels <- setdiff(unique(alpha$sex_norm), "NA")
if (length(sex_levels) >= 1) {
  p_alpha_sex <- ggplot(alpha_long, aes(x = group4, y = value)) +
    geom_boxplot(outlier.shape = NA) +
    geom_jitter(width = 0.15, alpha = 0.6) +
    facet_grid(metric ~ sex_norm, scales = "free_y") +
    theme_bw() +
    theme(axis.text.x = element_text(angle = 35, hjust = 1)) +
    labs(title = "Alpha diversity by group4 and sex", x = "group4", y = "value")
  safe_ggsave("results/figures/alpha_diversity_boxplots_by_sex.png", p_alpha_sex, 12, 6)
} else {
  message("[INFO] sex_norm has no informative levels — skipping sex-stratified alpha plot.")
}

# ------------------------------------------------------------
# Beta diversity (Bray-Curtis) + PCoA + PERMANOVA
# ------------------------------------------------------------
rel  <- sweep(ft, 2, colSums(ft), FUN = "/")
bray <- vegdist(t(rel), method = "bray")

# FIX: cmdscale with eig=TRUE can return negative eigenvalues (non-Euclidean distances).
# add=TRUE applies the Cailliez correction so all eigenvalues are >= 0,
# allowing correct % variance calculation on the axes.
k_max <- min(2, nrow(as.matrix(bray)) - 1)
ord   <- cmdscale(bray, k = k_max, eig = TRUE, add = TRUE)

eig_pos <- pmax(ord$eig, 0)
pct_var <- if (sum(eig_pos) > 0) round(100 * eig_pos[seq_len(k_max)] / sum(eig_pos), 1) else rep(0, k_max)

pcoa <- as.data.frame(ord$points) %>%
  setNames(paste0("PC", seq_len(ncol(ord$points)))) %>%
  rownames_to_column("sample_id") %>%
  left_join(meta, by = "sample_id")

p_beta <- ggplot(pcoa, aes(x = PC1, y = PC2, color = group4, shape = sex_norm)) +
  geom_point(size = 3, alpha = 0.85) +
  theme_bw() +
  labs(
    title = "PCoA (Bray-Curtis)",
    x = paste0("PC1 [", pct_var[1], "%]"),
    y = paste0("PC2 [", pct_var[2], "%]")
  )

safe_ggsave("results/figures/beta_pcoa_bray.png", p_beta, 7, 5)

# FIX: adonis2 crashes when a factor has only 1 level.
# Drop empty levels and check both group4 and sex_norm before building the formula.
# Also ensure row order in meta_perm matches the distance matrix labels.
bray_labels  <- rownames(as.matrix(bray))
meta_perm    <- meta %>%
  filter(sample_id %in% bray_labels) %>%
  mutate(
    group4   = droplevels(as.factor(group4)),
    sex_norm = droplevels(as.factor(sex_norm))
  )
meta_perm <- meta_perm[match(bray_labels, meta_perm$sample_id), ]

n_group4_lvl <- nlevels(meta_perm$group4)
n_sex_lvl    <- nlevels(meta_perm$sex_norm)

perm_formula <- if (n_group4_lvl >= 2 && n_sex_lvl >= 2) {
  as.formula("bray ~ group4 * sex_norm")
} else if (n_group4_lvl >= 2) {
  message("[INFO] sex_norm has only 1 level — PERMANOVA uses group4 only.")
  as.formula("bray ~ group4")
} else {
  message("[INFO] group4 has only 1 level — PERMANOVA skipped.")
  NULL
}

if (!is.null(perm_formula)) {
  perm <- adonis2(perm_formula, data = meta_perm, permutations = 999)
  capture.output(perm, file = "results/r/permanova_group4_sex.txt")
} else {
  writeLines("PERMANOVA skipped: not enough factor levels.",
             "results/r/permanova_group4_sex.txt")
}

# ------------------------------------------------------------
# Taxa barplots from exported relfreq tables (if present)
# ------------------------------------------------------------
plot_bar <- function(mat, level_name, top_n = 15) {
  common2 <- intersect(colnames(mat), meta$sample_id)
  if (length(common2) == 0) return(NULL)

  mat <- mat[, common2, drop = FALSE]
  m <- mat %>%
    as.data.frame() %>%
    rownames_to_column("taxon") %>%
    pivot_longer(-taxon, names_to = "sample_id", values_to = "abund") %>%
    left_join(meta, by = "sample_id")

  top <- m %>%
    group_by(taxon) %>%
    summarise(m = mean(abund), .groups = "drop") %>%
    arrange(desc(m)) %>%
    slice_head(n = top_n) %>%
    pull(taxon)

  m$taxon <- ifelse(m$taxon %in% top, m$taxon, "Other")

  p <- m %>%
    group_by(group4, sex_norm, sample_id, taxon) %>%
    summarise(abund = sum(abund), .groups = "drop") %>%
    ggplot(aes(x = sample_id, y = abund, fill = taxon)) +
    geom_col() +
    facet_grid(sex_norm ~ group4, scales = "free_x", space = "free_x") +
    theme_bw() +
    theme(axis.text.x = element_text(angle = 90, vjust = 0.5, hjust = 1)) +
    labs(
      title = paste0("Composition ", level_name, " (Top ", top_n, ")"),
      x     = "Sample",
      y     = "Relative abundance"
    )
  p
}

if (file.exists("results/exports/relfreq_L2.tsv")) {
  ph   <- read_biom_tsv("results/exports/relfreq_L2.tsv")
  p_ph <- plot_bar(ph, "Phylum", top_n = 12)
  if (!is.null(p_ph)) safe_ggsave("results/figures/taxa_barplot_phylum.png", p_ph, 12, 6)
}

if (file.exists("results/exports/relfreq_L6.tsv")) {
  ge   <- read_biom_tsv("results/exports/relfreq_L6.tsv")
  p_ge <- plot_bar(ge, "Genus", top_n = 15)
  if (!is.null(p_ge)) safe_ggsave("results/figures/taxa_barplot_genus.png", p_ge, 12, 6)
}

writeLines("OK", "results/r/_DONE.txt")
