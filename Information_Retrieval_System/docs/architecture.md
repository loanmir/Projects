# System Architecture

## Overview

The system is composed of four main layers:

1. **Data layer** — Downloads and preprocesses CVE records from the NVD API
2. **Index layer** — Builds the TF-IDF matrix and fits the Truncated SVD
3. **Query layer** — Projects queries into latent space and ranks documents
4. **Presentation layer** — Flask web UI and evaluation benchmarks

## Component Diagram

```
NVD REST API v2.0
       │
       ▼
┌─────────────────┐
│  nvd_downloader │  → data/raw/cve_corpus.json
└────────┬────────┘
         ▼
┌─────────────────┐
│  preprocessor   │  lowercase → tokenize → stopwords → stem
└────────┬────────┘
         ▼
┌─────────────────┐
│  tfidf_builder  │  TfidfVectorizer → sparse matrix → data/processed/
└────────┬────────┘
         ├──────────────────────┐
         ▼                      ▼
┌─────────────────┐    ┌─────────────────┐
│   svd_engine    │    │  TF-IDF raw     │
│  TruncatedSVD   │    │  (baseline)     │
│  k=50..300      │    └────────┬────────┘
└────────┬────────┘             │
         ▼                      ▼
┌─────────────────────────────────────┐
│            query_engine             │
│  project_query → cosine similarity  │
└────────┬──────────────┬────────────┘
         ▼              ▼
┌──────────────┐  ┌──────────────┐
│   Flask UI   │  │  benchmark   │
│  /search     │  │  MAP vs k    │
└──────────────┘  └──────────────┘
```

## Key Design Decisions

- **Sparse storage** for the TF-IDF matrix (scipy NPZ) — 10K CVE × ~11K vocab would be ~900MB dense
- **Joblib** for model persistence (SVD, vectorizer) — compatible with sklearn ecosystem
- **Index loaded once at Flask startup** — not per-query, to keep latency < 2s
- **TF-IDF baseline** kept in parallel with LSI for direct evaluation comparison
