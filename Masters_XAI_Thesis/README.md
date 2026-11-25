
# Refining Categorical Predicates in Decision Predicate Graphs
 
**Master's Thesis, MSc in Computer Engineering, University of Trieste (2025–2026)**
Lucas Lorenzo Jakin · Supervisor: Prof. Sylvio Barbon Jr. · Co-supervisor: Rafael Figueira Gonçalves
 
📄 [Full thesis (PDF)](./Thesis_Lucas_Lorenzo_Jakin.pdf)
 
## What the thesis is about
 
The thesis sits in the field of **Explainable AI (XAI)**. It works with the **Decision Predicate Graph (DPG)**, a method developed at the University of Trieste that explains a tree ensemble (e.g. a Random Forest) by merging all its trees into a single graph. Each node is a condition the trees test, and each path to a class shows how the model reaches a decision.
 
The problem I researched is how the DPG handles **categorical features**. Models need them one-hot encoded before training, so the graph ends up full of predicates like `Payment_Cash ≤ 0.5`. They can only be understood with the encoding table at hand. A single concept is also scattered across many nodes. The goal of the thesis is to express the DPG in the **original categorical vocabulary** (e.g. `Payment ∉ {Card, Cash}`), without changing the model or how the graph is built.
 
## What I did
 
- **Literature review:** studied how existing XAI techniques (LIME, SHAP, DiCE, Anchors, TreeSHAP, CatBoost) deal with categorical features, and why their strategies don't carry over to the DPG.
- **Problem analysis:** analysed both the DPG's formal definition and its reference implementation, and identified its limitations with categorical data. These show up at the level of single predicates, in the graph structure, in the analytics (centrality, communities, constraints) and in the code.
- **Solution design:** designed a set of transformations, applied to the finished graph, in four phases:
  1. **Conversion:** rewrites encoded predicates as membership or exclusion of categories.
  2. **Grouping:** merges consecutive conditions on the same feature, cloning shared nodes when needed.
  3. **Conjunctive Grouping:** merges conditions on different categorical features into one node.
  4. **Label Refinement:** removes redundant clauses and picks the most concise way to write each condition.
- **Implementation:** built the transformations and an experimental pipeline that trains the model, extracts the DPG and produces seven categorical views of it. Runs are tracked with Weights & Biases.
## How it was evaluated
 
The views were tested on **11 datasets** with different characteristics: fully categorical, mixed, high-cardinality features, and missing values. A dataset with no categorical features served as a control. Each view was compared on three aspects:
 
- **Structure:** graph size and label length, as proxies for readability.
- **Equivalence with the original DPG:** the same data rows are walked through both graphs to check that they produce the same explanations and decisions.
- **Fidelity to the model:** agreement with the Random Forest on unseen data.
A detailed case study on the **Bank Marketing** dataset shows step by step how each phase changes the graph.
 
## Key insights
 
- The transformations make the graph readable **without losing faithfulness**: the categorical views give the same explanations as the original DPG.
- How much a graph shrinks depends on its structure. Categorical-heavy graphs simplify the most. Graphs with cycles or many shared nodes change less.
- Categorical labels are longer than encoded ones, but they explain themselves. Choosing the shortest form for each condition gave the most concise labels.
- Checking decisions alone isn't enough to validate a transformation. Explanations have to be compared path by path.
- The remaining limits mostly come from how the DPG is built (e.g. pruning). This points to future work: newer DPG versions, models that handle categorical features natively (LightGBM, CatBoost), and a user study.
**Keywords:** Explainable AI, Decision Predicate Graphs, Random Forest, Categorical Features, Interpretability
 
