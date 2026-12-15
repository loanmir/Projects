# LSI Core

## Theory

Latent Semantic Indexing (LSI) uses Singular Value Decomposition to find a low-rank approximation of the term-document matrix, capturing latent semantic relationships between terms and resolving synonymy and polysemy.

### SVD Decomposition

Given TF-IDF matrix **M** of shape (n_docs × n_terms):

```
M ≈ U_k · Σ_k · V_k^T
```

Where:
- **U_k** — (n_docs × k) left singular vectors
- **Σ_k** — (k × k) diagonal matrix of singular values (non-increasing)
- **V_k^T** — (k × n_terms) right singular vectors
- **k** — number of latent dimensions (50, 100, 200, 300)

### Document Projection

Documents are projected into the latent space via `fit_transform`:

```
doc_vectors = U_k · Σ_k     shape: (n_docs × k)
```

This is equivalent to `M · V_k` since `M · V_k = U_k · Σ_k · V_k^T · V_k = U_k · Σ_k`
(V_k is column-orthonormal, so V_k^T · V_k = I_k).

### Query Projection

A query vector **q** (1 × n_terms) is projected into the same latent space via `transform`:

```
q_hat = q · V_k     shape: (1 × k)
```

**Note on the lecture formula**: Lecture 9 defines the query fold-in as **q̂ = Σ⁻¹ · Uᵀ · q**,
using the convention C = (terms × docs). In that convention documents are stored as columns of
V^T (without Σ scaling). The implementation follows sklearn's convention where M = (docs × terms),
documents are stored as U·Σ, and queries are projected as q·V. Both query and documents use the
same projection (multiplication by V_k), so they live in the same space and cosine similarity is
valid. The two variants weight latent dimensions differently: sklearn's approach gives higher
similarity weight to high-variance concepts (large singular values), which works well in practice.

### Ranking

Cosine similarity between query **q_hat** and each document vector **d_i**:

```
score(q, d_i) = (q_hat · d_i) / (||q_hat|| · ||d_i||)
```

Documents are ranked by descending similarity score and the top-k are returned.

## Implementation

- **`LSIEngine`** (`src/lsi/svd_engine.py`) — wraps `sklearn.TruncatedSVD`, handles fit/transform/save/load; exposes `project_query()` method for query fold-in
- **`search()`** (`src/lsi/query_engine.py`) — preprocesses raw text, builds TF-IDF vector, and delegates to `rank_documents()`
- **`rank_documents()`** (`src/lsi/query_engine.py`) — projects query into latent space via `lsi_engine.project_query()`, returns top-k CVE ranked by cosine similarity
- **`index_manager.py`** — fits and saves the LSI model to `data/processed/lsi_model.joblib`

## Choosing k

Benchmark results on 30 manually annotated queries (top_k=10):

| k               | P@10      | R@10      | MAP       |
|-----------------|-----------|-----------|-----------|
| TF-IDF baseline | 0.340     | 0.360     | 0.256     |
| 50              | 0.397     | 0.300     | 0.251     |
| 100             | 0.557     | 0.494     | 0.387     |
| **200**         | **0.540** | **0.495** | **0.431** |
| 300             | 0.500     | 0.490     | 0.419     |

k=200 achieves the best MAP. Beyond k=200 the model begins to fit term-level noise rather than
semantic structure, and performance degrades. The SVD "sweet spot" for a corpus of 10,000
CVE descriptions with 11,482 vocabulary terms is around k=200.
