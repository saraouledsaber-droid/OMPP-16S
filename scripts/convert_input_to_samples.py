#!/usr/bin/env python3
import argparse
import pandas as pd
import re

def norm_str(x):
    if pd.isna(x):
        return ""
    return str(x).strip()

def norm_site(site: str) -> str:
    s = (site or "").strip().lower()
    if s.startswith("port") or s in {"po","p"}:
        return "port"
    if s in {"sp","s"} or s.startswith("sub") or s.startswith("ging"):
        return "sp"
    if s in {"mock","control","neg","negative"}:
        return "mock"
    return s or "na"

def norm_status(status: str) -> str:
    s = (status or "").strip().lower()
    if s.startswith("hea") or s in {"healthy","health"}:
        return "hea"
    if s.startswith("peri") or s.startswith("perio") or s in {"periodontitis","per"}:
        return "peri"
    if s == "mock":
        return "mock"
    return s or "na"

def norm_sex(sex: str) -> str:
    s = (sex or "").strip().lower()
    if s in {"m","male","homme"}:
        return "m"
    if s in {"f","female","femme"}:
        return "f"
    if s in {"", "nan", "none"}:
        return "na"
    return s

def find_run_column(df: pd.DataFrame):
    # Find a column that contains SRR IDs
    for c in df.columns:
        col = df[c].astype(str).str.strip()
        if col.str.match(r"^(SRR|ERR|DRR)\d+$", na=False).any():
            return c
    return None

def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--input", required=True, help="Excel input (.xlsx)")
    ap.add_argument("--out", required=True, help="Output samples.csv")
    ap.add_argument("--sheet", default=None, help="Sheet name (optional)")
    ap.add_argument("--exclude-mock", action="store_true", help="Exclude mock rows")
    args = ap.parse_args()

    xl = pd.ExcelFile(args.input)
    sheet = args.sheet or xl.sheet_names[0]
    df = xl.parse(sheet)

    # If headers are unnamed, assume positional schema
    if len(df.columns) >= 4 and all(str(c).startswith("Unnamed") for c in df.columns[:4]):
        df = df.iloc[:, :4].copy()
        df.columns = ["run_accession","site","sex","status"]
    else:
        run_col = find_run_column(df)
        if run_col is None:
            raise SystemExit("Impossible de détecter la colonne SRR (run_accession).")
        # Best-effort mapping by header names; otherwise by position
        cols = {str(c).strip().lower(): c for c in df.columns}
        def pick(*keys):
            for k in keys:
                if k in cols:
                    return cols[k]
            return None
        site_col   = pick("site","sampling_site","location")
        sex_col    = pick("sex","sexe","gender")
        status_col = pick("status","statut","disease","condition","group","etat")

        out = pd.DataFrame()
        out["run_accession"] = df[run_col]
        out["site"] = df[site_col] if site_col is not None else (df.iloc[:, 1] if df.shape[1] > 1 else "")
        out["sex"] = df[sex_col] if sex_col is not None else (df.iloc[:, 2] if df.shape[1] > 2 else "")
        out["status"] = df[status_col] if status_col is not None else (df.iloc[:, 3] if df.shape[1] > 3 else "")
        df = out

    df = df.dropna(how="all")
    df["run_accession"] = df["run_accession"].map(norm_str)
    df = df[df["run_accession"].str.match(r"^(SRR|ERR|DRR)\d+$", na=False)].copy()
    if df.empty:
        raise SystemExit("Aucun SRR trouvé dans le fichier.")

    df["site"] = df["site"].map(norm_str).map(norm_site)
    df["status"] = df["status"].map(norm_str).map(norm_status)
    df["sex"] = df["sex"].map(norm_str)
    df["sex_norm"] = df["sex"].map(norm_sex)

    df["group4"] = df["site"] + "-" + df["status"]
    df["group8"] = df["group4"] + "-" + df["sex_norm"]
    df["group"] = df["group4"]  # backward compatibility

    if args.exclude_mock:
        df = df[df["group4"] != "mock-mock"].copy()
        df = df[df["site"] != "mock"].copy()
        df = df[df["status"] != "mock"].copy()
        df = df[df["group4"] != "mock"].copy()

    df["idx_in_group8"] = df.groupby("group8").cumcount() + 1
    df["sample_id"] = df.apply(lambda r: f"{r['group8']}-{int(r['idx_in_group8']):03d}", axis=1)

    df["forward_file"] = df["sample_id"] + "_R1.fastq.gz"
    df["reverse_file"] = df["sample_id"] + "_R2.fastq.gz"

    out_cols = ["sample_id","run_accession","forward_file","reverse_file","group","group4","group8","site","status","sex","sex_norm"]
    df[out_cols].to_csv(args.out, index=False)
    print(f"OK: wrote {args.out} ({len(df)} samples)")

if __name__ == "__main__":
    main()
