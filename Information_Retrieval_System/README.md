# CVE LSI IR System — Semantic Search over Software Vulnerabilities

> **Group project — original repository:** [github.com/francescacraievich/cve-lsi-ir](https://github.com/francescacraievich/cve-lsi-ir)
>
> This repo is my personal write-up of the project. The original repository is hosted on a colleague's account (Francesca Craievich), where all development, pull requests and CI happened. Full documentation: [francescacraievich.github.io/cve-lsi-ir](https://francescacraievich.github.io/cve-lsi-ir).

---

## About the Project

An Information Retrieval system for **CVE (Common Vulnerabilities and Exposures)** records that uses **Latent Semantic Indexing (LSI)** built on Truncated SVD. Given a natural-language query such as *"memory corruption in network parsers"*, the system retrieves semantically related vulnerabilities from the NVD corpus, even when the query uses different words from the CVE descriptions.

Keyword-based search struggles with **synonymy** (different words, same meaning) and **polysemy** (same word, different meanings), both of which are common in security language. LSI maps queries and documents into a shared low-dimensional *latent semantic space*, so retrieval is based on conceptual similarity rather than exact word overlap.

**Tech stack:** Python 3.11 · scikit-learn · SciPy · NumPy · NLTK · Flask · joblib · pytest · flake8 / black · GitHub Actions · Codecov · MkDocs

---

## What Was Built

### Pipeline

```
NVD REST API v2.0
       │
       ▼
  nvd_downloader   →  downloads 10,000 CVE records (JSON)
       │
       ▼
  preprocessor     →  lowercase → tokenize → stopwords → Porter stemming
       │
       ▼
  tfidf_builder    →  sparse TF-IDF matrix (10K docs × ~11.5K terms)
       │
       ├────────────────────────┐
       ▼                        ▼
  svd_engine (LSI)        TF-IDF baseline
  TruncatedSVD, k=200     raw cosine similarity
       │                        │
       ▼                        ▼
  query_engine             metrics + benchmark
  cosine ranking           P@10, R@10, MAP
       │
       ▼
  Flask web UI
```

### Components

| Layer | Module | Description |
|---|---|---|
| Data | `nvd_downloader.py` | Fetches CVEs from the NVD API with pagination, rate limiting and date filters |
| Data | `preprocessor.py` | Text cleaning with NLTK, including CVE-specific stopwords |
| Data | `tfidf_builder.py` | Builds and saves the sparse TF-IDF matrix and vectorizer |
| LSI | `svd_engine.py` | `LSIEngine` class wrapping Truncated SVD: fit, transform, query projection, persistence |
| LSI | `index_manager.py` | Trains and saves the LSI model; skips retraining if the model is already up to date |
| LSI | `query_engine.py` | Projects queries into latent space and ranks CVEs by cosine similarity |
| Evaluation | `metrics.py` | Precision@k, Recall@k, Average Precision, MAP |
| Evaluation | `benchmark.py` | LSI vs TF-IDF comparison across k ∈ {50, 100, 200, 300} |
| App | `flask_app.py` | Web interface for interactive search |

### Evaluation

The system was evaluated on **30 manually annotated queries** (351 query–document relevance pairs), covering vulnerability types such as buffer overflow, SQL injection, XSS, use-after-free, SSRF and path traversal, plus "semantic" queries phrased differently from the CVE text.

| System | k | P@10 | R@10 | MAP |
|---|---|---|---|---|
| TF-IDF baseline | – | 0.340 | 0.360 | 0.256 |
| LSI | 50 | 0.397 | 0.300 | 0.251 |
| LSI | 100 | 0.557 | 0.494 | 0.387 |
| **LSI** | **200** | **0.540** | **0.495** | **0.431** |
| LSI | 300 | 0.500 | 0.490 | 0.419 |

![Benchmark results](https://raw.githubusercontent.com/francescacraievich/cve-lsi-ir/main/data/images/benchmark_results.png)

**Key findings**

- LSI with **k = 200** outperforms the TF-IDF baseline by **+0.175 MAP (~+68%)**.
- Too few dimensions (k = 50) compress too much and lose topic distinctions; LSI then falls slightly below TF-IDF.
- Too many dimensions (k = 300) begin to fit term-level noise, so performance drops again.
- TF-IDF stays competitive on exact-keyword queries (e.g. "sql injection"). LSI's advantage is largest on paraphrased, multi-word queries (e.g. "malformed packet causes crash").

### Engineering Practices

- Feature-branch workflow with pull requests into `develop`, then `main`
- GitHub Actions CI running flake8, black and pytest, with coverage reported to Codecov
- Unit tests for every module
- Documentation site built with MkDocs and deployed to GitHub Pages
- Dev container and shared VS Code settings for a consistent environment

---

## My Contribution (Lucas Jakin — GitHub: `loanmir`)

I was responsible for the **LSI core engine** and the **evaluation metrics**: the mathematical heart of the system and the tools used to measure it.

### 1. LSI / SVD Engine — `src/lsi/svd_engine.py`

I designed and implemented the `LSIEngine` class, which every other part of the system relies on for semantic search:

- **`fit()`**: trains Truncated SVD on the TF-IDF document-term matrix and stores the document vectors in the latent space (U·Σ)
- **`transform()` / `project_query()`**: project new documents or queries into the same latent space using the learned weights, so query and documents can be compared with cosine similarity
- **`save_model()` / `load_model()`**: persist the trained model and document vectors with joblib, so the index is built once and reused (e.g. loaded once at Flask startup)
- **Defensive error handling**: rejects non-positive `n_components`, prevents fitting more components than there are documents, blocks use of an unfitted model, catches vocabulary-size mismatches between query and training matrix, and handles missing model files
- Detailed comments explaining the LSI theory behind each step (U, Σ, Vᵀ decomposition, synonymy and polysemy)

### 2. Index Manager — `src/lsi/index_manager.py`

- Script that loads the TF-IDF matrix, trains the LSI model and saves it to disk
- **Model freshness check**: compares file timestamps and skips retraining when the saved model is newer than the TF-IDF matrix
- Clear error messages when the data pipeline has not been run yet

### 3. Exploring the choice of k

- Wrote an early benchmarking script that fitted LSI for k ∈ {50, 100, 200, 300} and reported the **explained variance** retained at each k. This was a first look at the dimensionality trade-off, before the retrieval-quality benchmark was in place. It was later replaced by the full MAP-based benchmark.

### 4. Evaluation Metrics — `src/evaluation/metrics.py`

I implemented the IR metrics used to compare LSI against the TF-IDF baseline:

- **Precision@k**: how "pure" the top-k results are
- **Recall@k**: what fraction of all relevant documents appear in the top-k
- **Average Precision**: rewards ranking relevant documents higher
- **Mean Average Precision (MAP)**: AP averaged over all queries; the headline metric of the benchmark

### 5. Testing

- `tests/test_svd_engine.py`: tests for engine initialization, input validation, fitting, transform/projection and model save/load
- `tests/test_metrics.py`: unit tests for precision, recall and average precision, including edge cases (empty inputs, k ≤ 0, perfect and worst-case rankings)

### Team

| Member | Main areas |
|---|---|
| **Lucas Jakin** (`loanmir`) | LSI/SVD engine, index manager, k exploration, evaluation metrics, related tests |
| Francesca Craievich (`francescacraievich`) | Project setup and CI, NVD data pipeline (downloader, preprocessing, TF-IDF), Flask UI, ground-truth annotation, documentation |
| `Mixer97` | Query engine (ranking and search), LSI vs TF-IDF benchmark, related tests |

---

## Running the Project

See the [original repository](https://github.com/francescacraievich/cve-lsi-ir) for full setup instructions. In short:

```bash
git clone https://github.com/francescacraievich/cve-lsi-ir.git
cd cve-lsi-ir
pip install -r requirements.txt
python -m nltk.downloader stopwords punkt

python -m src.data.nvd_downloader --count 10000 \
    --start-date 2025-12-23T00:00:00.000 --end-date 2026-04-27T00:00:00.000
python -m src.data.tfidf_builder      # build TF-IDF index
python -m src.lsi.index_manager       # fit and save the LSI model
python -m src.app.flask_app           # web UI at http://localhost:5000
python -m src.evaluation.benchmark    # LSI vs TF-IDF benchmark
```

---

*Original project licensed under MIT. See the [original repository](https://github.com/francescacraievich/cve-lsi-ir/blob/main/LICENSE).*
