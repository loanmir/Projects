# Data Pipeline

## 1. NVD Download (`src/data/nvd_downloader.py`)

Data is sourced from the [NVD REST API v2.0](https://nvd.nist.gov/developers/vulnerabilities).

- **Endpoint**: `https://services.nvd.nist.gov/rest/json/cves/2.0`
- **Pagination**: `resultsPerPage=2000`, incremented `startIndex`
- **Rate limiting**: 6-second sleep between requests (unauthenticated limit)
- **API key**: Set `NVD_API_KEY` env var for higher throughput
- **Output**: `data/raw/cve_corpus.json` — list of `{cve_id, description}`
- **Corpus**: 10,000 CVEs **published on NVD between 2025-12-23 and 2026-04-27**. CVE IDs span
  2011–2026 because NVD retroactively adds old vulnerabilities; ~85% of IDs are dated 2025–2026.

```bash
python -m src.data.nvd_downloader --count 10000 \
    --start-date 2025-12-23T00:00:00.000 \
    --end-date   2026-04-27T00:00:00.000
```

## 2. Preprocessing (`src/data/preprocessor.py`)

Each CVE description goes through this pipeline:

| Step | Example Input | Example Output |
| ---- | ------------- | --------------- |
| Lowercase | `Buffer Overflow` | `buffer overflow` |
| Tokenize (NLTK word_tokenize) | `buffer overflow` | `["buffer", "overflow"]` |
| Remove non-alphabetic tokens | `["CVE", "-", "2023", "overflow"]` | `["CVE", "overflow"]` |
| Remove stopwords (English + CVE-specific) | `["vulnerability", "buffer"]` | `["buffer"]` |
| Min length filter (≥3 chars) | `["ab", "overflow"]` | `["overflow"]` |
| Stem (Porter) | `["vulnerabilities"]` | `["vulner"]` |

CVE-specific stopwords removed in addition to standard English stopwords:
`vulnerability`, `allow`, `attacker`, `remote`, `via`, `could`, `may`, `aka`, `cve`, `use`, `used`, `using`.

## 3. TF-IDF Matrix (`src/data/tfidf_builder.py`)

- Uses `TfidfVectorizer()` with sklearn defaults (no `sublinear_tf`, no `min_df`/`max_df` cutoffs)
- Default IDF formula: `log((1 + n) / (1 + df)) + 1` with L2 normalization per document
- Saved as **scipy sparse NPZ** (not dense) to `data/processed/`

```bash
python -m src.data.tfidf_builder
```
