# CVE LSI IR System

Welcome to the documentation for the **CVE Latent Semantic Indexing Information Retrieval System** — a university project that applies LSI to the NVD corpus of software vulnerabilities.

## What this system does

Given a natural-language query (e.g., *"memory corruption in network parsers"*), the system retrieves semantically relevant CVE records from the NVD corpus, even when the query words differ from the words in the CVE descriptions.

## Sections

- **[Architecture](architecture.md)** — System design and component overview
- **[Data Pipeline](data_pipeline.md)** — How CVE data is downloaded and preprocessed
- **[LSI Core](lsi_core.md)** — Truncated SVD, latent space, and query projection
- **[Evaluation](evaluation.md)** — Benchmark methodology and results
