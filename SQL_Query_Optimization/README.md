# SQL Query Optimization – BTS On-Time Performance Database

University project for the **Data Management** course, which covers SQL syntax and usage as well as physical query optimization in relational databases.

## Overview

The goal of the project was to take a fixed set of five analytical SQL queries and make them as fast as possible in **PostgreSQL**, using three families of physical optimization structures:

- **Indexes** (B-tree, composite, index-only scans)
- **Materialized views** (pre-aggregation and pre-filtering, with query rewrites)
- **Fragmentation** (range partitioning by year)

Every change was measured not only in execution time, but also in disk space and build/maintenance cost, so that each improvement could be judged against what it costs.

## The data

The project uses the **BTS (Bureau of Transportation Statistics) On-Time Performance** dataset, which records every domestic flight operated by US carriers: scheduled and actual times, delays by cause, cancellations, distances and aircraft tail numbers.

The data is organized as a **star schema**, with one large fact table (`fact_flights`) and small dimension tables for dates, carriers, airports and cancellation reasons. The work was carried out in two stages:

- **Stage 1** – two years of data (2023–2024), about 13.9 million flights
- **Stage 2** – the full dataset (2017–2025), about 58.6 million flights, used to check whether the chosen structures still work as the data grows

## The queries

Each of the five queries stresses the database in a different way:

| Query | Question | Main difficulty |
|-------|----------|-----------------|
| Q7  | How did each carrier's volume and on-time performance change between two years? | Full-table aggregation, no `WHERE` clause |
| Q8  | Which routes grew the most from one year to the next? | Scans the fact table twice |
| Q12 | Which aircraft flew two late flights on the same day? | Self-join of the fact table |
| Q13 | Which airports act as "delay propagation hubs"? | Self-join plus `GROUP BY` over all pairs |
| Q15 | Which carriers operated from every airport in a given set of hubs? | Relational division (double `NOT EXISTS`) |

## What I did

The project was organized in phases, each isolating the effect of one technique:

0. **Baseline** – measured the raw queries with `EXPLAIN (ANALYZE, BUFFERS)` and studied the data distribution
1. **Indexes** – added indexes on the fact table and verified that the planner actually uses them
2. **Join strategies** – forced Hash, Merge and Nested Loop joins to check whether the planner's choice is the best one
3. **Materialized views** – replaced the indexes with three MVs, rewrote the queries and verified the results with `EXCEPT` in both directions
4. **Mixed approach** – combined MVs with indexes built on top of them
5. **Full database** – loaded all nine years and repeated the measurements
6. **Fragmentation** – partitioned the largest MV by year and evaluated both query performance and maintenance cost

In short, indexes solved the lookups and self-joins, materialized views solved the aggregations, and the combination of the two brought the total execution time of the query set from about 105 seconds to about 10 seconds on the smaller database. On the full database the speedups grew even larger, while partitioning paid off mainly on maintenance, making a single-year reload about 7× faster than a full rebuild.

## Repository contents

- `project_optimization.sql` – all the queries, structures and measurements, phase by phase, with comments
- `load_any_year.sql` – script that loads one year of data from the staging table into the star schema, with sanity and integrity checks
- Data_Management_Project_JAKIN (PDF) – full description of the method, the execution plans and the results
