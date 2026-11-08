





--- QUERIES TO OPTIMIZE!

--- Q7: "Between two given years, how did each carrier’s volume and on-time performance change?""

SELECT c.carrier_code,
       SUM(CASE WHEN d.year = :year_a THEN 1 ELSE 0 END) AS flights_a,
       SUM(CASE WHEN d.year = :year_b THEN 1 ELSE 0 END) AS flights_b,
       ROUND(100.0 * SUM(CASE WHEN d.year = :year_b THEN 1 ELSE 0 END)
             / NULLIF(SUM(CASE WHEN d.year = :year_a THEN 1 ELSE 0 END), 0) - 100, 2) AS pct_growth,
       ROUND(100.0 * SUM(CASE WHEN d.year = :year_a AND f.arr_delay > 15 THEN 1 ELSE 0 END)
             / NULLIF(SUM(CASE WHEN d.year = :year_a THEN 1 ELSE 0 END), 0), 2) AS late_pct_a,
       ROUND(100.0 * SUM(CASE WHEN d.year = :year_b AND f.arr_delay > 15 THEN 1 ELSE 0 END)
             / NULLIF(SUM(CASE WHEN d.year = :year_b THEN 1 ELSE 0 END), 0), 2) AS late_pct_b
FROM fact_flights f
JOIN dim_carrier c ON c.carrier_key = f.carrier_key
JOIN dim_date d ON d.date_key = f.date_key
GROUP BY c.carrier_code
ORDER BY pct_growth DESC;






--- Q8: "Which routes that had at least a minimum traffic in the first year grew the most in the second year?"

SELECT o.airport_code AS origin, dst.airport_code AS dest,
       a.flights_a, b.flights_b,
       ROUND(100.0 * b.flights_b / NULLIF(a.flights_a, 0) - 100, 2) AS pct_growth
FROM
  (SELECT f.origin_airport_key, f.dest_airport_key, COUNT(*) AS flights_a
   FROM fact_flights f
   WHERE f.date_key BETWEEN :ya_start AND :ya_end
   GROUP BY f.origin_airport_key, f.dest_airport_key) a
JOIN
  (SELECT f.origin_airport_key, f.dest_airport_key, COUNT(*) AS flights_b
   FROM fact_flights f
   WHERE f.date_key BETWEEN :yb_start AND :yb_end
   GROUP BY f.origin_airport_key, f.dest_airport_key) b
ON a.origin_airport_key = b.origin_airport_key AND a.dest_airport_key = b.dest_airport_key
JOIN dim_airport o ON o.airport_key = a.origin_airport_key
JOIN dim_airport dst ON dst.airport_key = a.dest_airport_key
WHERE a.flights_a >= :min_flights_a
ORDER BY pct_growth DESC
LIMIT :top_k;






--- Q12: "Pairs of flights flown by the same aircraft on the same day, both arriving more than a threshold of minutes late."

SELECT c.carrier_code, f1.tail_number, f1.date_key,
       f1.flight_number AS first_flight, f1.arr_delay AS first_delay,
       f2.flight_number AS second_flight, f2.arr_delay AS second_delay
FROM fact_flights f1
JOIN fact_flights f2
  ON f2.tail_number = f1.tail_number
 AND f2.date_key = f1.date_key
 AND f2.flight_id > f1.flight_id
 AND f2.crs_dep_time > f1.crs_dep_time
JOIN dim_carrier c ON c.carrier_key = f1.carrier_key
WHERE f1.date_key BETWEEN :start_date_key AND :end_date_key
  AND f1.arr_delay > :delay_minutes
  AND f2.arr_delay > :delay_minutes
  AND f1.tail_number IS NOT NULL
ORDER BY f1.date_key, f1.tail_number
LIMIT :top_k;





--- Q13: "Which airports most often play the role of “propagation hub”, that is the aircraft arrives late and then departs late from there the same day."

SELECT o.airport_code AS hub,
       COUNT(*) AS chain_delays,
       ROUND(AVG(f1.arr_delay), 2) AS avg_inbound_delay,
       ROUND(AVG(f2.dep_delay), 2) AS avg_outbound_delay
FROM fact_flights f1
JOIN fact_flights f2
  ON f2.tail_number = f1.tail_number
 AND f2.date_key = f1.date_key
 AND f2.origin_airport_key = f1.dest_airport_key
 AND f2.crs_dep_time > f1.crs_arr_time
JOIN dim_airport o ON o.airport_key = f1.dest_airport_key
WHERE f1.date_key BETWEEN :start_date_key AND :end_date_key
  AND f1.arr_delay > :delay_minutes
  AND f2.dep_delay > :delay_minutes
  AND f1.tail_number IS NOT NULL
GROUP BY o.airport_code
HAVING COUNT(*) >= :min_chains
ORDER BY chain_delays DESC
LIMIT :top_k;






--- Q15: "Which carriers operated flights, in the chosen year, departing from every airport in a given set of hubs? Double NOT EXISTS, the classic relational-division pattern."

SELECT c.carrier_code, c.carrier_name
FROM dim_carrier c
WHERE NOT EXISTS (
  SELECT 1 FROM dim_airport o
  WHERE o.airport_code = ANY(:hub_array)
    AND NOT EXISTS (
      SELECT 1 FROM fact_flights f
      JOIN dim_date d ON d.date_key = f.date_key
      WHERE f.carrier_key = c.carrier_key
        AND f.origin_airport_key = o.airport_key
        AND d.year = :year))
ORDER BY c.carrier_code;



------------------------------------------------------------------------- PHASE 0 - BASELINE ------------------------------------------------------------------
--- No additional structure support; Size and time for execution of raw queries

-- STEP 1) Checking whether there are indexes
SELECT indexname, indexdef
FROM pg_indexes
WHERE tablename = 'fact_flights';








--- STEP 2) Table sizes needed for reference in order to compare the cost budget in later phases

-- Size of the fact table alone
SELECT pg_size_pretty(pg_relation_size('fact_flights')) AS fact_table_size;
-- RESULT: 1712 MB


-- Size including its indexes (should be minimal at baseline)
SELECT pg_size_pretty(pg_total_relation_size('fact_flights')) AS fact_total_size;
-- RESULT: 2011 MB


-- Full database size
SELECT pg_size_pretty(pg_database_size(current_database())) AS db_size;
-- RESULT: 5947 MB


-- Row count (exact)
SELECT COUNT(*) FROM fact_flights;
-- RESULT: 13.9 M


-- Dimension sizes for reference
SELECT pg_size_pretty(pg_relation_size('dim_carrier')) AS dim_carrier_size, -- RESULT: 8192 bytes
       pg_size_pretty(pg_relation_size('dim_airport')) AS dim_airport_size, -- RESULT: 32 kB
       pg_size_pretty(pg_relation_size('dim_date'))    AS dim_date_size;    -- RESULT: 48 kB


-- dim_carrier rows = 15
-- dim_airport rows = 355
-- dim_date rows = 731








--- STEP 3) Understanding the data distribution. Before starting optimizing, we need to understand HOW THE DATA ACTUALLY LOOKS LIKE.
--- For having also a better understanding of step4 results(EXPLAIN ANALYZE)
--- Queries for getting a MENTAL MODEL OF THE DATA before touching any optimization structure


-- How many flights per year
SELECT d.year, COUNT(*) AS flights
FROM fact_flights f
JOIN dim_date d ON d.date_key = f.date_key
GROUP BY d.year ORDER BY d.year;
-- The query tells us how 13.9 million rows are distributed across the two years
-- Needed for example if using index on "DATE_KEY" and filtering by year, the effectiveness of the index depends on the selectivity
-- If one have more distribution and the other less than it would make sense to have an index. If it would be 50/50 then planner might do SEQUENTIAL SCAN
-- RESULT: 2023 -> 6.847.899 flights
--         2024 -> 7.079.061 flights



-- How many distinct tail numbers and NULL tails (relevant for Q12/Q13)				
SELECT COUNT(DISTINCT tail_number) AS distinct_tails,
       COUNT(*) FILTER (WHERE tail_number IS NULL) AS null_tails
FROM fact_flights;
-- It tells how many unique aircrafts exist in the data and how many rows have not tail number at all.
-- Very relevant for Q12 and Q13 since both have a SELF-JOIN(fact_flights with fact_flights) ON (tail_number,date_key)
-- so finding two rows with same tail number on same day
-- IMPORTANT: it matters how many times a tail number appears in a single day
-- The more flights epr tail per day, the larger the intermediate join result!

-- Counting the NULL tails, because both Q12 and Q13 filter out "tail_number" IS NOT NULL
-- if 10% of rows have NULL tail_numbers, then self-join will work on 90% and not 100%
-- RESULT: distinct_tails = 6340
--         null_tails = 35638





-- How many distinct (origin, dest) route pairs (relevant for Q8)
SELECT COUNT(DISTINCT (origin_airport_key, dest_airport_key)) AS distinct_routes
FROM fact_flights;
--Q8 does two FULL SCANS on fact_flights and groups each one by (origin_airport_key, dest_airport_key)
-- When the two subquery results are then joined together, the join size is bounded by this number. 
-- If there are 5000 distinct routes, each subquery produces at most 5000 rows, and the final join is cheap. 
-- To keep into account for expecting the size of a possible MV on Q8
-- RESULT: distinct_routes = 7093





-- Fraction of cancelled flights (relevant to understand Q12/Q13 filtering)
SELECT COUNT(*) FILTER (WHERE cancelled = true)  AS cancelled,
       COUNT(*) FILTER (WHERE cancelled = false) AS operated,
       ROUND(100.0 * COUNT(*) FILTER (WHERE cancelled = true) / COUNT(*), 2) AS cancel_pct
FROM fact_flights;
-- in both Q12 and Q13 we have "f1.arr_delay > :delay_minutes AND f2.dep_delay > :delay_minutes"
-- and so it is basically build on cancelled=False INDIRECTLY
-- FOr cancelled flights arr_delay is NULL
-- If cancellation rate is 2%(so low) then queries are working on 98% and so it wouldn't change much, it is not a dramatic reduction
-- But if it would be 15%, then filtering cancelled flights out would reduce the SELF-JOIN INPUT! -> Can get much benefit from pre-filtering
-- Important to take into account for phase 3 when building an MV for these two queries
-- RESULT: cancelled = 184.258
--         operated = 13.742.702
--         cancel_percentage = 1.32%







-- STEP 4) Running each query with EXPLAIN ANALYZE 
-- Remember to put values instead of placeholders from original queries
-- Capturing the EXECUTION PLAN of each query
-- EXPLAIN --> Alone shows the plan without running the query
-- EXPLAIN ANALYZE --> shows plan and runs query
-- BUFFERS --> Additionally tells how many data pages were read from disk versus from memory



-- 1) Query Q7
-- :year_a = 2023 ; :year_b = 2024

EXPLAIN (ANALYZE, BUFFERS, FORMAT TEXT)
SELECT c.carrier_code,
       SUM(CASE WHEN d.year = 2023 THEN 1 ELSE 0 END) AS flights_a,
       SUM(CASE WHEN d.year = 2024 THEN 1 ELSE 0 END) AS flights_b,
       ROUND(100.0 * SUM(CASE WHEN d.year = 2024 THEN 1 ELSE 0 END)
             / NULLIF(SUM(CASE WHEN d.year = 2023 THEN 1 ELSE 0 END), 0) - 100, 2) AS pct_growth,
       ROUND(100.0 * SUM(CASE WHEN d.year = 2023 AND f.arr_delay > 15 THEN 1 ELSE 0 END)
             / NULLIF(SUM(CASE WHEN d.year = 2023 THEN 1 ELSE 0 END), 0), 2) AS late_pct_a,
       ROUND(100.0 * SUM(CASE WHEN d.year = 2024 AND f.arr_delay > 15 THEN 1 ELSE 0 END)
             / NULLIF(SUM(CASE WHEN d.year = 2024 THEN 1 ELSE 0 END), 0), 2) AS late_pct_b
FROM fact_flights f
JOIN dim_carrier c ON c.carrier_key = f.carrier_key
JOIN dim_date d ON d.date_key = f.date_key
GROUP BY c.carrier_code
ORDER BY pct_growth DESC;

-- Query:          Q7 baseline
-- Planning time:  6.391 ms --> second run 0.6 ms
-- Execution time: 5399.406 ms  (5.4 seconds)
-- Seq Scan:       Yes — full scan of fact_flights, 13.9M rows total (4,642,320 × 3 workers)
-- Parallelism:    Yes — 2 workers + leader -> already a benefit
-- Join strategy:  Hash Join for dim_carrier (15 rows) and dim_date (731 rows)
-- Disk pages read:        ~217,000–219,000 per run (table does not fit in cache)
-- Pages in cache:         ~1,700 (negligible fraction of total)
-- Hash spill:     No — Batches: 1 for all hash nodes
-- Filter rows removed: None — no WHERE clause, all rows processed
-- Key insight:    No index can help Q7 in its current form. Only pre-aggregation (materialized view) can avoid the full 13.9M row scan.
--		       Q7 benefits from a materialized view (MV1), not from an index on the base table, because only pre-aggregation can avoid the full scan.
-- Total wall clock time: 05.451 --> "time for the query to complete"




-- 2) Query Q8
-- ya_start = 20230101 ; ya_end = 20231231 ; :yb_start = 20240101 ; :yb_end = 20241231 ; :min_flights_a = 100 ; :top_k = 20

EXPLAIN (ANALYZE, BUFFERS, FORMAT TEXT)
SELECT o.airport_code AS origin, dst.airport_code AS dest,
       a.flights_a, b.flights_b,
       ROUND(100.0 * b.flights_b / NULLIF(a.flights_a, 0) - 100, 2) AS pct_growth
FROM
  (SELECT f.origin_airport_key, f.dest_airport_key, COUNT(*) AS flights_a
   FROM fact_flights f
   WHERE f.date_key BETWEEN 20230101 AND 20231231
   GROUP BY f.origin_airport_key, f.dest_airport_key) a
JOIN
  (SELECT f.origin_airport_key, f.dest_airport_key, COUNT(*) AS flights_b
   FROM fact_flights f
   WHERE f.date_key BETWEEN 20240101 AND 20241231
   GROUP BY f.origin_airport_key, f.dest_airport_key) b
  ON  a.origin_airport_key = b.origin_airport_key
  AND a.dest_airport_key   = b.dest_airport_key
JOIN dim_airport o   ON o.airport_key   = a.origin_airport_key
JOIN dim_airport dst ON dst.airport_key = a.dest_airport_key
WHERE a.flights_a >= 100
ORDER BY pct_growth DESC
LIMIT 20;

-- Query:              Q8
-- Execution time:     2793 ms  (~2.8 seconds)
-- Planning time:      0.492 ms

-- Seq Scans on fact_flights:  TWO parallel seq scans (one per subquery)
--   - Scan 1 (2023): reads all rows, keeps 2,282,633/worker, discards 2,359,687/worker
--   - Scan 2 (2024): reads all rows, keeps 2,359,687/worker, discards 2,282,633/worker
-- Parallelism:        2 workers + leader on each subquery scan
-- Join strategy:      Hash Join for both dim_airport joins (355 rows each, trivial)
--                     Hash Join to combine the two subquery results
-- Hash spill:         None — Batches: 1 everywhere, all fits in memory
-- Rows after HAVING filter (min 100 flights): 1,247 routes dropped from 2023 subquery
-- Final matching routes (in both years):  5,300
-- Disk pages read:    430,618  (table not cached — same situation as Q7)
-- Pages from cache:   7,622    (negligible)

-- Key insight #1:   Q8 is the only query that scans fact_flights TWICE.
--                  At baseline this costs roughly 2× the I/O of Q7,
--                  yet it ran faster than Q7 because the date filter
--                  cuts each scan roughly in half before aggregation.

-- Key insight #2:   Each scan discards ~half the table after reading it.
--                  An index on date_key would allow each subquery to
--                  skip the irrelevant year entirely, cutting each scan
--                  from 13.9M rows to ~7M rows. --> Index would help if placed at date_key!

-- Key insight #3:   MV2 (mv_route_year_count) will eliminate both full
--                  scans entirely. The MV pre-aggregates by
--                  (origin, dest, year), so Q8 becomes a join of two
--                  small aggregated results (~5,000–7,000 rows each)
--                  with no access to fact_flights at all. --> Materialized view MV2 would help

-- Key insight #4:   The HAVING filter (>= 100 flights) removed 1,247
--                  routes from the 2023 result — about 19% of routes
--                  had fewer than 100 flights. This is useful context
--                  for understanding result sizes.







-- 3) Query Q12
-- :start_date_key = 20230101 ; :end_date_key = 20231231 ; :delay_minutes = 30 ; :top_k = 50

EXPLAIN (ANALYZE, BUFFERS, FORMAT TEXT)
SELECT c.carrier_code, f1.tail_number, f1.date_key,
       f1.flight_number AS first_flight, f1.arr_delay AS first_delay,
       f2.flight_number AS second_flight, f2.arr_delay AS second_delay
FROM fact_flights f1
JOIN fact_flights f2
  ON  f2.tail_number   = f1.tail_number
  AND f2.date_key      = f1.date_key
  AND f2.flight_id     > f1.flight_id
  AND f2.crs_dep_time  > f1.crs_dep_time
JOIN dim_carrier c ON c.carrier_key = f1.carrier_key
WHERE f1.date_key BETWEEN 20230101 AND 20231231
  AND f1.arr_delay    > 30
  AND f2.arr_delay    > 30
  AND f1.tail_number IS NOT NULL
ORDER BY f1.date_key, f1.tail_number
LIMIT 50;

-- Query:              Q12
-- Execution time:     9563 ms  (~9.6 seconds) 
-- Planning time:      0.665 ms

-- Seq Scans on fact_flights:  TWO parallel seq scans (self-join)
--   - Scan f1: reads all rows, keeps ~860K (date + tail NOT NULL + arr_delay > 30)   -> THREE FILTERS TOGETHER
--            discards 4,355,666/worker — 94% of table thrown away
--   - Scan f2: reads all rows, keeps ~1.78M (arr_delay > 30 only)	-> DATE & TAIL HANDLED BY JOIN CONDITION
--              discards 4,047,523/worker — 87% of table thrown away

-- Join strategy:      Merge Join on (date_key, tail_number)
--                    — requires sorting both inputs before joining !!!
--                    — NOT a Hash Join like Q7 and Q8

-- Sort spill to disk: YES — BOTH sorts spilled to disk (critical finding)
--  - f2 sort: ~63 MB written to disk (external merge)
--  - f1 sort: ~39 MB written to disk (external merge)
--  - Total temp disk I/O: ~102 MB
--  - Cause: work_mem too small to hold sorted inputs in memory
--  - Check with: SHOW work_mem;

-- Post-join filter:   284 rows removed by flight_id and crs_dep_time conditions --> f2.flight_id > f1.flight_id AND f2.crs_dep_time >f1. ...
-- Final rows before LIMIT: 155 pairs found
-- Rows returned:      50 (LIMIT applied)

-- Index used:         dim_carrier_pkey only (for the final 50 Nested Loop lookups)
--                    No index used on fact_flights itself

-- Disk pages read:    427,234 shared + 12,771 temp written + 2,908 temp read
-- Pages from cache:   11,278 (still negligible — table not cached)

-- Key insight #1:   Both sorts spilled to disk because work_mem is too small.
--                  This is the dominant cost. Increasing work_mem would
--                  allow in-memory sorts and could significantly reduce
--                  execution time even without any structural changes.
--                  This is worth testing as a quick experiment in Phase 2.

-- Key insight #2:   94% of f1 rows are read and discarded immediately.
--                  An index on (tail_number, date_key) would let the
--                  planner probe only matching rows for the self-join
--                  instead of scanning the full table. Index would work STRONGLY!

-- Key insight #3:   MV3 (mv_delayed_flights) pre-filters cancelled flights
--                  and NULL tail numbers, reducing the self-join inputs
--                  significantly before any query runs. Materialized View MV3 would help a lot!

-- Key insight #4:   The planner chose Merge Join (requiring sort) rather
--                  than Hash Join. In Phase 2, force Hash Join and compare
--                  — with work_mem constraints, Hash Join may also spill,
--                  but it is worth measuring.







-- 4) Query Q13
-- :start_date_key = 20230101 ; :end_date_key = 20231231 ; :delay_minutes = 30 ; :min_chains = 10 ; :top_k = 20

EXPLAIN (ANALYZE, BUFFERS, FORMAT TEXT)
SELECT o.airport_code AS hub,
       COUNT(*) AS chain_delays,
       ROUND(AVG(f1.arr_delay), 2) AS avg_inbound_delay,
       ROUND(AVG(f2.dep_delay), 2) AS avg_outbound_delay
FROM fact_flights f1
JOIN fact_flights f2
  ON  f2.tail_number        = f1.tail_number
  AND f2.date_key           = f1.date_key
  AND f2.origin_airport_key = f1.dest_airport_key
  AND f2.crs_dep_time       > f1.crs_arr_time
JOIN dim_airport o ON o.airport_key = f1.dest_airport_key
WHERE f1.date_key BETWEEN 20230101 AND 20231231
  AND f1.arr_delay  > 30
  AND f2.dep_delay  > 30
  AND f1.tail_number IS NOT NULL
GROUP BY o.airport_code
HAVING COUNT(*) >= 10
ORDER BY chain_delays DESC
LIMIT 20;

-- Query:              Q13
-- Execution time:     37,270 ms  (~37.3 seconds)
-- Planning time:      1.354 ms
/*
Seq Scans on fact_flights:  TWO scans (self-join), but with a critical difference
  - Scan f1 (inbound): NON-PARALLEL seq scan — single process only					--> NOT PARALLEL SCAN
                        reads all 13.9M rows, keeps 859,962, discards 13,066,998
                        94% of the table thrown away
                        This scan alone took ~10,878 ms		--> Single process scan with no parallel workers, much slower than equivalent scans Q7, Q8, Q12
  - Scan f2 (outbound): Parallel seq scan (2 workers + leader)
                         keeps ~599,443/worker, discards ~4,042,877/worker
                         87% of the table thrown away

Join strategy:      Merge Join on (dest_airport_key, tail_number, date_key)
                    — same strategy as Q12, requires sorting both inputs
                    Post-join filter (crs_dep_time > crs_arr_time) removed 45,106 rows
                    Intermediate result: 140,420 pairs/worker (vs 155 in Q12)

Sort spill to disk: YES — ALL sorts spilled to disk (worse than Q12)!!
  - f1 sort:  ~81 MB written to disk
  - f2 sort:  ~56 MB written to disk
  - final sort for GROUP BY: ~10 MB to disk
  - Total temp disk I/O: ~147 MB (vs ~102 MB in Q12)

Hash Join:          dim_airport joined via Hash Join (355 rows, 22kB — trivial)
HAVING filter:      removed 18 airport groups with fewer than 10 chain delays
Final result:       329 hub airports, top 20 returned by LIMIT

Disk pages read:    814,523 shared (nearly double Q12's 427,234)
                    18,484 temp pages written, 18,412 temp read
Pages from cache:   61,886 (higher than other queries — some f1 pages cached
                    from the long non-parallel scan warming the cache)

Key insight #1:   f1 was scanned WITHOUT parallelism — a single process read
                  all 13.9M rows. This one scan took ~10,878 ms, more than
                  the entire Q12 execution. This is the dominant cost driver.		--> IMPORTANT!
                  The planner's decision not to parallelize f1 here is a
                  significant finding to highlight.

Key insight #2:   Sort spill is ~147 MB total — larger than Q12's ~102 MB
                  because the intermediate join result (140,420 pairs/worker)
                  is far larger. Q12 benefited from LIMIT reducing its
                  effective join size; Q13 has GROUP BY which requires
                  processing ALL pairs before returning anything.

Key insight #3:   The post-join filter removed 45,106 rows — these were
                  pairs where the aircraft's departure was not actually
                  after its arrival (crs_dep_time <= crs_arr_time).
                  This cannot be pushed into the scan because it involves
                  both f1 and f2 columns simultaneously.

Key insight #4:   An index on (tail_number, date_key) with included columns
                  (arr_delay, dep_delay, dest_airport_key, origin_airport_key)
                  would help both scans avoid reading irrelevant rows. Index would be SUITABLE!
                  MV3 (mv_delayed_flights) pre-filters the table and would
                  eliminate the 94%/87% waste on both sides of the join. MV3 would be SUITABLE!

*/








-- 5) Query Q15
-- :hub_array = ARRAY['ATL','ORD','DFW','DEN','LAX'] ; :year = 2023

EXPLAIN (ANALYZE, BUFFERS, FORMAT TEXT)
SELECT c.carrier_code, c.carrier_name
FROM dim_carrier c
WHERE NOT EXISTS (
  SELECT 1 FROM dim_airport o
  WHERE o.airport_code = ANY(ARRAY['ATL','ORD','DFW','DEN','LAX'])
    AND NOT EXISTS (
      SELECT 1 FROM fact_flights f
      JOIN dim_date d ON d.date_key = f.date_key
      WHERE f.carrier_key        = c.carrier_key
        AND f.origin_airport_key = o.airport_key
        AND d.year               = 2023))
ORDER BY c.carrier_code;

-- Query:              Q15
-- Execution time:     49,665 ms  (~49.7 seconds) — slowest query in the set
-- Planning time:      0.589 ms

/*
Query structure:    Double NOT EXISTS (relational division)
                    Fundamentally different from Q7/Q8/Q12/Q13 —
                    uses correlated subqueries, not joins			-- IMPORTANT !!

Outer scan:         Index Scan on dim_carrier — 15 rows, trivial
Middle scan:        Seq Scan on dim_airport filtered to 5 hubs,
                    materialized in memory — cheap
Correlated subquery executions: 52 loops (15 carriers × 5 hubs,
                    with some short-circuit exits)

Inner scan per execution:
  - Full Seq Scan on fact_flights every time
  - Rows read per execution:    ~2,296,741 (entire table)
  - Rows kept per execution:    ~50.87
  - Rows discarded per execution: 2,296,690 (99.998% waste)
  - Total effective rows read:  52 × 13.9M ≈ 723 million rows

Parallelism:        NONE — correlated subqueries cannot be parallelized
Sort spill:         None — no sorts in this plan	--> No sorting here!
Temp I/O:           None

dim_date join:      Index Scan on dim_date_pkey (2,645 lookups) to
                    filter year = 2023 after carrier+airport match
                    Some flights matched carrier+airport but wrong year
                    (1 row removed per filter on average)

Rows removed by Anti Join filter: 44 (carrier,hub) pairs where carrier
                    does serve that hub — NOT EXISTS returned false
Final result:       7 carriers that serve all 5 hubs in 2023

Disk pages read:    1,693,998 — by far the highest in the query set
                    (~4× Q13, ~8× Q8)
Pages from cache:   195,743 — highest cache hit count too, because
                    the same table pages are read 52 times and warm
                    the cache across repeated subquery executions

Key insight #1:   52 full sequential scans of fact_flights is the
                  core problem. Each scan reads 13.9M rows to find
                  ~51 relevant ones — 99.998% waste per execution.
                  Total rows processed: ~723 million.

Key insight #2:   An index on (carrier_key, origin_airport_key, date_key)
                  is the single most impactful optimization in the
                  entire query set. It would reduce each of the 52
                  subquery executions from a 13.9M row scan to a
                  ~51 row index probe. Expected speedup: 100x or more.

Key insight #3:   No parallelism is possible with correlated subqueries
                  in PostgreSQL. The index is the only structural fix
                  at the base table level. The optional query rewrite
                  (converting to a GROUP BY aggregation) would also
                  enable parallelism and is worth implementing.

Key insight #4:   Cache hit count is highest here (195,743) because		--> Highest count of cache hits!
                  the same pages are read 52 times — later executions
                  of the subquery benefit from pages cached by earlier
                  ones. Despite this, execution is still 49.7 seconds
                  because 52 full scans overwhelm even a warm cache.

*/













------------------------------------------------------------------------- PHASE 1 - INDEXES ------------------------------------------------------------------

-- PREPARATION STEP)
SHOW work_mem; -- because of the massive spills to disk --> Every time opening file again it resets to 4MB
SET work_mem = '256MB'; -- allowing the sorts in Q12 and Q13 to stay in memory, separating the sort spill cost from the scan cost.
-- For measuring the pure effect of the index

ANALYZE fact_flights;  -- Updating planner's statistics so it makes accurate decisions about wheter to use new indexes


-- STEP 1) 
-- Record size of fact_flights before any index
SELECT pg_size_pretty(pg_relation_size('fact_flights')) AS fact_table_size;			-- SAME AS IN THE BEGINNING
SELECT pg_size_pretty(pg_total_relation_size('fact_flights')) AS fact_total_size;   -- SAME AS IN THE BEGINNING
SELECT pg_size_pretty(pg_indexes_size('fact_flights'))        AS existing_index_size  -- SIZE OF EXISTING INDEXES -> PRIMARY KEY INDEX



-- STEP 2)
-- Creating IDNEXES one by one
-- Creating them in order of impact --> most impactful first


-- Index 1 for Q15 - highest priority
CREATE INDEX idx_ff_carrier_origin_date
ON fact_flights (carrier_key, origin_airport_key, date_key);
-- Equality conditions before range conditions, that is why we have this order --> carrier, origin, date --> Following standard rule for composite index column ordering
-- It transforms 52 full sequential scans into 52 index probes that go to the matching rows everytime. Speed up of about 100x
-- Recording its size:
SELECT pg_size_pretty(pg_relation_size('idx_ff_carrier_origin_date')) AS index_size; --> RESULT: 124MB



-- Index 2 for Q12 and Q13 (self-joins)
CREATE INDEX idx_ff_tail_date
ON fact_flights (tail_number, date_key);
-- Tail and then date, since we have first the equality condition and then the equality in the join. Tail number first also because is more selective column
-- Allows planner to probe inner side of self-join via index scan instead of full table scan or sort-based merge join.
--  Instead of sorting 13.9M rows to enable a merge join, the planner can use this index to find matching (tail_number, date_key) pairs directly.
-- Recording its size:
SELECT pg_size_pretty(pg_relation_size('idx_ff_tail_date')) AS index_size; --> RESULT: 200MB



-- Index 3 for Q8 (route year comparison)
CREATE INDEX idx_ff_route_date
ON fact_flights (origin_airport_key, dest_airport_key, date_key);
-- Two subqueries of Q8 group by (origin_airport_key, dest_airport_key) and filter by date_key BETWEEN start AND end. Two airpory keys go first because they are grouping columns, date_key last
-- Allows each subquery to use range scan on date_key within each route combination, rather than reading full table and filtering afterwards.
-- Planner could also choose BITMAP INDEX SCAN to read only pages relevant to given year range
-- Recording its size:
SELECT pg_size_pretty(pg_relation_size('idx_ff_route_date')) AS index_size; --> RESULT: 198MB



-- Index 4 for Q7 (carrier year aggregation)
CREATE INDEX idx_ff_date_carrier
ON fact_flights (date_key, carrier_key);
-- Index may or MAY NOT BE USED --> Because Q7 has no WHERE CLAUSE, so planner might still prefer a parallel sequential scan. Verifying it later!! 			IMPORTANT!!!
-- Q7 reads reads all rows using CASE to split by year. Index can help only if planner decides to index scan covering DATE_KEY and CARRIER_KEY without touching heap
-- Recording its size:
SELECT pg_size_pretty(pg_relation_size('idx_ff_date_carrier')) AS index_size; --> 95MB



-- TOTAL INDEX SIZE:
-- Total index size on fact_flights
SELECT pg_size_pretty(pg_indexes_size('fact_flights')) AS total_index_size;  	--> RESULT: 915MB	size of index!!!
-- Compare against database size
SELECT pg_size_pretty(pg_database_size(current_database())) AS db_size; 		--> RESULT: 6564MB  size of database!!!
-- Ratio of indexes to database
SELECT ROUND(100.0 * pg_indexes_size('fact_flights') / 
       pg_database_size(current_database()), 1) AS index_pct_of_db;				--> RESULT: 13.9% -> Good result! Its well within the comparable-size constraint, Still space to add MVs!!
	   																			-->				  -> With indexes achieved dramatic speedups at storage cost of only 12.9% of db




-- STEP 3) Verifying if index is actually used														RESULTS IN word file!!!
-- First, force the planner to use indexes by disabling seq scans temporarily and then test again

-- Q15:

SET enable_seqscan = off;
EXPLAIN (ANALYZE, BUFFERS, FORMAT TEXT)
SELECT c.carrier_code, c.carrier_name
FROM dim_carrier c
WHERE NOT EXISTS (
  SELECT 1 FROM dim_airport o
  WHERE o.airport_code = ANY(ARRAY['ATL','ORD','DFW','DEN','LAX'])
    AND NOT EXISTS (
      SELECT 1 FROM fact_flights f
      JOIN dim_date d ON d.date_key = f.date_key
      WHERE f.carrier_key        = c.carrier_key
        AND f.origin_airport_key = o.airport_key
        AND d.year               = 2023))
ORDER BY c.carrier_code;

-- setting on
SET enable_seqscan = on;							
EXPLAIN (ANALYZE, BUFFERS, FORMAT TEXT)
SELECT c.carrier_code, c.carrier_name
FROM dim_carrier c
WHERE NOT EXISTS (
  SELECT 1 FROM dim_airport o
  WHERE o.airport_code = ANY(ARRAY['ATL','ORD','DFW','DEN','LAX'])
    AND NOT EXISTS (
      SELECT 1 FROM fact_flights f
      JOIN dim_date d ON d.date_key = f.date_key
      WHERE f.carrier_key        = c.carrier_key
        AND f.origin_airport_key = o.airport_key
        AND d.year               = 2023))
ORDER BY c.carrier_code;


-- Q13:

SET enable_seqscan = off;
EXPLAIN (ANALYZE, BUFFERS, FORMAT TEXT)
SELECT o.airport_code AS hub,
       COUNT(*) AS chain_delays,
       ROUND(AVG(f1.arr_delay), 2) AS avg_inbound_delay,
       ROUND(AVG(f2.dep_delay), 2) AS avg_outbound_delay
FROM fact_flights f1
JOIN fact_flights f2
  ON  f2.tail_number        = f1.tail_number
  AND f2.date_key           = f1.date_key
  AND f2.origin_airport_key = f1.dest_airport_key
  AND f2.crs_dep_time       > f1.crs_arr_time
JOIN dim_airport o ON o.airport_key = f1.dest_airport_key
WHERE f1.date_key BETWEEN 20230101 AND 20231231
  AND f1.arr_delay  > 30
  AND f2.dep_delay  > 30
  AND f1.tail_number IS NOT NULL
GROUP BY o.airport_code
HAVING COUNT(*) >= 10
ORDER BY chain_delays DESC
LIMIT 20;

SET enable_seqscan = on;
EXPLAIN (ANALYZE, BUFFERS, FORMAT TEXT)
SELECT o.airport_code AS hub,
       COUNT(*) AS chain_delays,
       ROUND(AVG(f1.arr_delay), 2) AS avg_inbound_delay,
       ROUND(AVG(f2.dep_delay), 2) AS avg_outbound_delay
FROM fact_flights f1
JOIN fact_flights f2
  ON  f2.tail_number        = f1.tail_number
  AND f2.date_key           = f1.date_key
  AND f2.origin_airport_key = f1.dest_airport_key
  AND f2.crs_dep_time       > f1.crs_arr_time
JOIN dim_airport o ON o.airport_key = f1.dest_airport_key
WHERE f1.date_key BETWEEN 20230101 AND 20231231
  AND f1.arr_delay  > 30
  AND f2.dep_delay  > 30
  AND f1.tail_number IS NOT NULL
GROUP BY o.airport_code
HAVING COUNT(*) >= 10
ORDER BY chain_delays DESC
LIMIT 20;


-- Q12

SET enable_seqscan = off;
EXPLAIN (ANALYZE, BUFFERS, FORMAT TEXT)
SELECT c.carrier_code, f1.tail_number, f1.date_key,
       f1.flight_number AS first_flight, f1.arr_delay AS first_delay,
       f2.flight_number AS second_flight, f2.arr_delay AS second_delay
FROM fact_flights f1
JOIN fact_flights f2
  ON  f2.tail_number   = f1.tail_number
  AND f2.date_key      = f1.date_key
  AND f2.flight_id     > f1.flight_id
  AND f2.crs_dep_time  > f1.crs_dep_time
JOIN dim_carrier c ON c.carrier_key = f1.carrier_key
WHERE f1.date_key BETWEEN 20230101 AND 20231231
  AND f1.arr_delay    > 30
  AND f2.arr_delay    > 30
  AND f1.tail_number IS NOT NULL
ORDER BY f1.date_key, f1.tail_number
LIMIT 50;

SET enable_seqscan = on;
EXPLAIN (ANALYZE, BUFFERS, FORMAT TEXT)
SELECT c.carrier_code, f1.tail_number, f1.date_key,
       f1.flight_number AS first_flight, f1.arr_delay AS first_delay,
       f2.flight_number AS second_flight, f2.arr_delay AS second_delay
FROM fact_flights f1
JOIN fact_flights f2
  ON  f2.tail_number   = f1.tail_number
  AND f2.date_key      = f1.date_key
  AND f2.flight_id     > f1.flight_id
  AND f2.crs_dep_time  > f1.crs_dep_time
JOIN dim_carrier c ON c.carrier_key = f1.carrier_key
WHERE f1.date_key BETWEEN 20230101 AND 20231231
  AND f1.arr_delay    > 30
  AND f2.arr_delay    > 30
  AND f1.tail_number IS NOT NULL
ORDER BY f1.date_key, f1.tail_number
LIMIT 50;


-- Q8

SET enable_seqscan = off;
EXPLAIN (ANALYZE, BUFFERS, FORMAT TEXT)
SELECT o.airport_code AS origin, dst.airport_code AS dest,
       a.flights_a, b.flights_b,
       ROUND(100.0 * b.flights_b / NULLIF(a.flights_a, 0) - 100, 2) AS pct_growth
FROM
  (SELECT f.origin_airport_key, f.dest_airport_key, COUNT(*) AS flights_a
   FROM fact_flights f
   WHERE f.date_key BETWEEN 20230101 AND 20231231
   GROUP BY f.origin_airport_key, f.dest_airport_key) a
JOIN
  (SELECT f.origin_airport_key, f.dest_airport_key, COUNT(*) AS flights_b
   FROM fact_flights f
   WHERE f.date_key BETWEEN 20240101 AND 20241231
   GROUP BY f.origin_airport_key, f.dest_airport_key) b
  ON  a.origin_airport_key = b.origin_airport_key
  AND a.dest_airport_key   = b.dest_airport_key
JOIN dim_airport o   ON o.airport_key   = a.origin_airport_key
JOIN dim_airport dst ON dst.airport_key = a.dest_airport_key
WHERE a.flights_a >= 100
ORDER BY pct_growth DESC
LIMIT 20;

SET enable_seqscan = on;
EXPLAIN (ANALYZE, BUFFERS, FORMAT TEXT)
SELECT o.airport_code AS origin, dst.airport_code AS dest,
       a.flights_a, b.flights_b,
       ROUND(100.0 * b.flights_b / NULLIF(a.flights_a, 0) - 100, 2) AS pct_growth
FROM
  (SELECT f.origin_airport_key, f.dest_airport_key, COUNT(*) AS flights_a
   FROM fact_flights f
   WHERE f.date_key BETWEEN 20230101 AND 20231231
   GROUP BY f.origin_airport_key, f.dest_airport_key) a
JOIN
  (SELECT f.origin_airport_key, f.dest_airport_key, COUNT(*) AS flights_b
   FROM fact_flights f
   WHERE f.date_key BETWEEN 20240101 AND 20241231
   GROUP BY f.origin_airport_key, f.dest_airport_key) b
  ON  a.origin_airport_key = b.origin_airport_key
  AND a.dest_airport_key   = b.dest_airport_key
JOIN dim_airport o   ON o.airport_key   = a.origin_airport_key
JOIN dim_airport dst ON dst.airport_key = a.dest_airport_key
WHERE a.flights_a >= 100
ORDER BY pct_growth DESC
LIMIT 20;


-- Q7

SET enable_seqscan = off;
EXPLAIN (ANALYZE, BUFFERS, FORMAT TEXT)
SELECT c.carrier_code,
       SUM(CASE WHEN d.year = 2023 THEN 1 ELSE 0 END) AS flights_a,
       SUM(CASE WHEN d.year = 2024 THEN 1 ELSE 0 END) AS flights_b,
       ROUND(100.0 * SUM(CASE WHEN d.year = 2024 THEN 1 ELSE 0 END)
             / NULLIF(SUM(CASE WHEN d.year = 2023 THEN 1 ELSE 0 END), 0) - 100, 2) AS pct_growth,
       ROUND(100.0 * SUM(CASE WHEN d.year = 2023 AND f.arr_delay > 15 THEN 1 ELSE 0 END)
             / NULLIF(SUM(CASE WHEN d.year = 2023 THEN 1 ELSE 0 END), 0), 2) AS late_pct_a,
       ROUND(100.0 * SUM(CASE WHEN d.year = 2024 AND f.arr_delay > 15 THEN 1 ELSE 0 END)
             / NULLIF(SUM(CASE WHEN d.year = 2024 THEN 1 ELSE 0 END), 0), 2) AS late_pct_b
FROM fact_flights f
JOIN dim_carrier c ON c.carrier_key = f.carrier_key
JOIN dim_date d ON d.date_key = f.date_key
GROUP BY c.carrier_code
ORDER BY pct_growth DESC;

SET enable_seqscan = on;
EXPLAIN (ANALYZE, BUFFERS, FORMAT TEXT)
SELECT c.carrier_code,
       SUM(CASE WHEN d.year = 2023 THEN 1 ELSE 0 END) AS flights_a,
       SUM(CASE WHEN d.year = 2024 THEN 1 ELSE 0 END) AS flights_b,
       ROUND(100.0 * SUM(CASE WHEN d.year = 2024 THEN 1 ELSE 0 END)
             / NULLIF(SUM(CASE WHEN d.year = 2023 THEN 1 ELSE 0 END), 0) - 100, 2) AS pct_growth,
       ROUND(100.0 * SUM(CASE WHEN d.year = 2023 AND f.arr_delay > 15 THEN 1 ELSE 0 END)
             / NULLIF(SUM(CASE WHEN d.year = 2023 THEN 1 ELSE 0 END), 0), 2) AS late_pct_a,
       ROUND(100.0 * SUM(CASE WHEN d.year = 2024 AND f.arr_delay > 15 THEN 1 ELSE 0 END)
             / NULLIF(SUM(CASE WHEN d.year = 2024 THEN 1 ELSE 0 END), 0), 2) AS late_pct_b
FROM fact_flights f
JOIN dim_carrier c ON c.carrier_key = f.carrier_key
JOIN dim_date d ON d.date_key = f.date_key
GROUP BY c.carrier_code
ORDER BY pct_growth DESC;

-- Results of INDEX PHASE 1 are on the word document!!!!


-- STEP 4) Measuring execution times (already executed, just results)
-- With work_mem = 256MB and seqScan ON
-- RESULTS in word file!







------------------------------------------------------------------------- PHASE 2 - JOIN STRATEGY EXPLORATION ------------------------------------------------------------------

-- This phase does NOT ADD any new structures. Indexes are the same. Purpose is to FORCE DIFFERENT JOIN IMPLEMENTATIONS using Postgres SET commands
-- Measuring whether planner's natural choice is optimal or whether different strategy performs better.

SET work_mem = '256MB';
SET enable_seqscan = on;  -- back to normal

-- Testing the 3 possible Postgresql join implementations: HASH, NESTED_LOOP, MERGE join


-- STEP 1) Created table in word document defining the ORIGINAL JOIN STRATEGY selected by planner!


-- STEP 2)
-- For each query we run 3 FORCED CONFIGURATIONS + NATURAL ONE
-- Not storing all the commands because of length problems... just the first one for Q7
-- Results in word document

-- Force the strategy
SET enable_hashjoin = off;   -- forbid Hash Join
SET enable_nestloop = off;   -- forbid Nested Loop
SET enable_mergejoin = off;  -- forbid Merge Join

-- Run EXPLAIN ANALYZE
EXPLAIN (ANALYZE, BUFFERS, FORMAT TEXT) <query>;

-- Reset immediately after
RESET enable_hashjoin;
RESET enable_nestloop;
RESET enable_mergejoin;




------------------------------------------------------------------------- PHASE 3 - MATERIALIZED VIEWS ONLY w/ NO INDEXES ------------------------------------------------------------------

-- Confirm 4 indexes exist and that there are NO materialized views yet
SELECT indexname, pg_size_pretty(pg_relation_size(indexname::regclass)) AS size
FROM pg_indexes
WHERE tablename = 'fact_flights'
AND indexname LIKE 'idx_ff_%';

SELECT matviewname FROM pg_matviews;

-- Take a look again above at the CURRENT TOTAL INDEX SIZE and at the CURRENT DATABASE SIZE


-- STEP 1) Dropping all the indexes from Phase 1
DROP INDEX idx_ff_carrier_origin_date;
DROP INDEX idx_ff_tail_date;
DROP INDEX idx_ff_route_date;
DROP INDEX idx_ff_date_carrier;

SELECT indexname FROM pg_indexes
WHERE tablename = 'fact_flights'	--> No indexes should remain (maybe just the one on primary key)
AND indexname LIKE 'idx_ff_%';



-- STEP 2) Creating the Materialized views
-- Three MV in total
-- Each MV MUST support AT LEAST 2 queries and must not be a direct materialization of a single query


-- 1) MV1 - mv_flight_year_summary 	--> It supports Q7 and Q8
CREATE MATERIALIZED VIEW mv_flight_year_summary AS
SELECT
    f.carrier_key,
    f.origin_airport_key,
    f.dest_airport_key,
    d.year,
    COUNT(*)                                                AS flights,
    SUM(CASE WHEN f.arr_delay > 15 THEN 1 ELSE 0 END)     AS late15_cnt,
    SUM(CASE WHEN f.cancelled THEN 1 ELSE 0 END)           AS cancelled_cnt,
    AVG(f.arr_delay)                                        AS avg_arr_delay,
    AVG(f.dep_delay)                                        AS avg_dep_delay
FROM fact_flights f
JOIN dim_date d ON d.date_key = f.date_key
GROUP BY f.carrier_key, f.origin_airport_key, f.dest_airport_key, d.year;
-- It contains one row per (carrier, origin airport, destination airport, year) combination
-- Is a finer grain than either Q7 or Q8 strictly needs, but it supports both

-- Record its size
SELECT pg_size_pretty(pg_relation_size('mv_flight_year_summary')) AS mv1_size;  --> RESULT: 2560 kB
-- Also check row count
SELECT COUNT(*) FROM mv_flight_year_summary;  --> RESULT: 26.0003 rows




-- 2) MV2 - mv_delayed_flights 	--> It supports Q12 and Q13

CREATE MATERIALIZED VIEW mv_delayed_flights AS
SELECT
    f.flight_id,
    f.tail_number,
    f.date_key,
    f.carrier_key,
    f.origin_airport_key,
    f.dest_airport_key,
    f.flight_number,
    f.arr_delay,
    f.dep_delay,
    f.crs_dep_time,
    f.crs_arr_time
FROM fact_flights f
WHERE f.tail_number IS NOT NULL
--  AND f.cancelled = false;
-- It contains  every non-cancelled flight with a valid tail number, 
-- with all columns needed for the self-joins in Q12 and Q13.
-- No delay threshold is applied because ":delay_minutes" is a parameter that varies.
-- Other info on the doc file!!

-- Record its size
SELECT pg_size_pretty(pg_relation_size('mv_delayed_flights')) AS mv2_size;		--> RESULT: 1004MB
-- Also check row count
SELECT COUNT(*) FROM mv_delayed_flights;  	--> RESULT: 13.742.702 rows




-- 3) MV3 - mv_carrier_aiport_year 	--> It supports Q15 and Q7
CREATE MATERIALIZED VIEW mv_carrier_airport_year AS
SELECT DISTINCT
    f.carrier_key,
    f.origin_airport_key,
    d.year
FROM fact_flights f
JOIN dim_date d ON d.date_key = f.date_key;
-- Contains one row per (carrier, origin airport, year) combination that actually exists in the data 
-- — i.e. every carrier-airport-year combination where at least one flight was operated. 
-- At most 15 carriers × 355 airports × 2 years = 10,650 rows — extremely small, will always fit in cache.


-- Record its size
SELECT pg_size_pretty(pg_relation_size('mv_carrier_airport_year')) AS mv3_size;		--> RESULT: 256 kB
-- Also check row count
SELECT COUNT(*) FROM mv_carrier_airport_year;		--> RESULT: 3467 rows


-- Record total size 
-- Individual MV sizes
SELECT
    matviewname,
    pg_size_pretty(pg_relation_size(matviewname::regclass)) AS size,
    (SELECT COUNT(*) FROM mv_flight_year_summary)  AS rows_mv1
FROM pg_matviews
ORDER BY pg_relation_size(matviewname::regclass) DESC;

-- Total MV size
SELECT pg_size_pretty(
    pg_relation_size('mv_flight_year_summary') +
    pg_relation_size('mv_delayed_flights') +
    pg_relation_size('mv_carrier_airport_year')
) AS total_mv_size;		

-- MV size as percentage of database
SELECT ROUND(100.0 * (
    pg_relation_size('mv_flight_year_summary') +
    pg_relation_size('mv_delayed_flights') +
    pg_relation_size('mv_carrier_airport_year')
) / pg_database_size(current_database()), 1) AS mv_pct_of_db; 	--> RESULT: MVs take 14.5 % of total DB!





-- STEP 3) Writing the RE-WRITTEN queries
-- For each query we must have a re-written version that reads from the MV instead of from "fact_flights"
-- The re-writes must produce IDENTICAL RESULTS to the originals


-- 1) Rewritten Q7 using MV1
-- Q7 needs carrier-level year aggregation. MV1 stores data at the finer (carrier, origin, dest, year) grain, so you roll up by summing over all routes
-- the MV pre-computes flights and late15_cnt per (carrier, route, year). Summing these over all routes per carrier gives the correct carrier-level totals. 
-- The late15_cnt counts are additive so summing them is mathematically correct.
SELECT
    c.carrier_code,
    SUM(CASE WHEN m.year = 2023 THEN m.flights    ELSE 0 END) AS flights_a,
    SUM(CASE WHEN m.year = 2024 THEN m.flights    ELSE 0 END) AS flights_b,
    ROUND(100.0 * SUM(CASE WHEN m.year = 2024 THEN m.flights ELSE 0 END)
          / NULLIF(SUM(CASE WHEN m.year = 2023 THEN m.flights ELSE 0 END), 0)
          - 100, 2) AS pct_growth,
    ROUND(100.0 * SUM(CASE WHEN m.year = 2023 THEN m.late15_cnt ELSE 0 END)
          / NULLIF(SUM(CASE WHEN m.year = 2023 THEN m.flights ELSE 0 END), 0),
          2) AS late_pct_a,
    ROUND(100.0 * SUM(CASE WHEN m.year = 2024 THEN m.late15_cnt ELSE 0 END)
          / NULLIF(SUM(CASE WHEN m.year = 2024 THEN m.flights ELSE 0 END), 0),
          2) AS late_pct_b
FROM mv_flight_year_summary m
JOIN dim_carrier c ON c.carrier_key = m.carrier_key
GROUP BY c.carrier_code
ORDER BY pct_growth DESC;




-- 2) Rewritten Q8 using MV1
-- Q8 needs route-level year counts. MV1 already stores data at (carrier, origin, dest, year) grain. Roll up by summing over all carriers per route
-- Summing flights over all carriers per route gives the total route traffic, which is what Q8 needs. The MV never touches fact_flights for this query.
SELECT
    o.airport_code   AS origin,
    dst.airport_code AS dest,
    a.flights_a,
    b.flights_b,
    ROUND(100.0 * b.flights_b / NULLIF(a.flights_a, 0) - 100, 2) AS pct_growth
FROM
    (SELECT origin_airport_key, dest_airport_key,
            SUM(flights) AS flights_a
     FROM mv_flight_year_summary
     WHERE year = 2023
     GROUP BY origin_airport_key, dest_airport_key) a
JOIN
    (SELECT origin_airport_key, dest_airport_key,
            SUM(flights) AS flights_b
     FROM mv_flight_year_summary
     WHERE year = 2024
     GROUP BY origin_airport_key, dest_airport_key) b
  ON  a.origin_airport_key = b.origin_airport_key
  AND a.dest_airport_key = b.dest_airport_key
JOIN dim_airport o   ON o.airport_key   = a.origin_airport_key
JOIN dim_airport dst ON dst.airport_key = a.dest_airport_key
WHERE a.flights_a >= 100
ORDER BY pct_growth DESC
LIMIT 20;




-- 3) Rewritten Q12 using MV2
-- Structure is identical to the original, just replacing fact_flights with mv_delayed_flights
-- MV2 pre-filters out cancelled flights and NULL tail numbers, reducing the self-join inputs from 13.9M rows to only the relevant subset. 
-- The delay threshold filter (arr_delay > 30) is still applied at query time because it is a parameter.
SELECT
    c.carrier_code,
    f1.tail_number,
    f1.date_key,
    f1.flight_number  AS first_flight,
    f1.arr_delay      AS first_delay,
    f2.flight_number  AS second_flight,
    f2.arr_delay      AS second_delay
FROM mv_delayed_flights f1
JOIN mv_delayed_flights f2
  ON  f2.tail_number = f1.tail_number
  AND f2.date_key = f1.date_key
  AND f2.flight_id > f1.flight_id
  AND f2.crs_dep_time > f1.crs_dep_time
JOIN dim_carrier c ON c.carrier_key = f1.carrier_key
WHERE f1.date_key BETWEEN 20230101 AND 20231231
  AND f1.arr_delay > 30
  AND f2.arr_delay > 30
ORDER BY f1.date_key, f1.tail_number
LIMIT 50;




-- 4) Rewritten Q13 using MV2
-- Structure is identical to the original, just replacing fact_flights with mv_delayed_flights
SELECT
    o.airport_code              AS hub,
    COUNT(*)                    AS chain_delays,
    ROUND(AVG(f1.arr_delay), 2) AS avg_inbound_delay,
    ROUND(AVG(f2.dep_delay), 2) AS avg_outbound_delay
FROM mv_delayed_flights f1
JOIN mv_delayed_flights f2
  ON  f2.tail_number = f1.tail_number
  AND f2.date_key = f1.date_key
  AND f2.origin_airport_key = f1.dest_airport_key
  AND f2.crs_dep_time > f1.crs_arr_time
JOIN dim_airport o ON o.airport_key = f1.dest_airport_key
WHERE f1.date_key BETWEEN 20230101 AND 20231231
  AND f1.arr_delay > 30
  AND f2.dep_delay > 30
GROUP BY o.airport_code
HAVING COUNT(*) >= 10
ORDER BY chain_delays DESC
LIMIT 20;




-- 5) Rewritten Q15 using MV3
-- Replacing the inner correlated subquery scan of fact_flights with a lookup into the tiny MV
-- The 52 full table scans of 13.9M rows each become 52 lookups into a MV with at most ~10,650 rows. 
-- The entire MV fits in cache after the first access, making subsequent lookups essentially free. 
-- This should give similar performance to the Phase 1 index approach but through a completely different mechanism.
SELECT c.carrier_code, c.carrier_name
FROM dim_carrier c
WHERE NOT EXISTS (
    SELECT 1 FROM dim_airport o
    WHERE o.airport_code = ANY(ARRAY['ATL','ORD','DFW','DEN','LAX'])
      AND NOT EXISTS (
          SELECT 1 FROM mv_carrier_airport_year m
          WHERE m.carrier_key = c.carrier_key
            AND m.origin_airport_key = o.airport_key
            AND m.year = 2023))
ORDER BY c.carrier_code;







-- STEP 4) Verifying correctness of rewrites
-- Can verify in the following way:
-- Should return ZERO rows if results are identical
(<original query>)
EXCEPT
(<mv rewrite query>);

-- Also checking the reverse direction
(<mv rewrite query>)
EXCEPT
(<original query>);
-- If both both directions return zero rows, then the results are the same



-- 1) Q7 - MV1 rewrite is CORRECT

-- 2) Q8 - MV1 rewrite is CORRECT

-- 3) Q12 - MV2 rewrite is CORRECT

-- 4) Q13 - MV2 rewrite is NOT CORRECT
	-- It does not return the same results
	-- To fix it I decided to Remove the cancelled filter from MV
	-- So I dropped and recreated the MV2 without the cancelled=false filter
	-- Directly changed the above description and initialization, BUT still can talk about it in the doc
	-- Q13 - MV2 rewrite is NOW CORRECT

-- 5) Q15 - MV3 rewrite is CORRECT



-- STEP 5) Measure execution times for all 5 queries
-- Running each MV rewrite query version
SET work_mem = '256MB';
SET enable_seqscan = on;


-- 1) Q7 using mv_flight_year_summary
	-- RESULT: 25.49 ms
-- 2) Q8 using mv_flight_year_summary
	-- RESULT: 99.916 ms
-- 3) Q12 using mv_delayed_flights
	-- RESULT: 8774.25 ms
-- 4) Q13 using mv_delayed_flights
	-- RESULT: 36000.775 ms
-- 5) Q15 using mv_carrier_airport_year
	-- RESULT: 1.47 ms

SELECT
    matviewname,
    pg_size_pretty(pg_relation_size(matviewname::regclass)) AS size,
    pg_relation_size(matviewname::regclass) AS size_bytes
FROM pg_matviews
ORDER BY size_bytes DESC;
-- Cost of each MV:
-- mv_delayed_flights --> 1015 MB
-- mv_flight_year_summary --> 2560 kB
-- mv_carrier_airport_year --> 152 kB
-- TOTAL SIZE --> 1017 MB








------------------------------------------------------------------------- PHASE 4 - MIXED APPROACH ------------------------------------------------------------------

-- Combining Phase 1 and Phase 3
-- Adding the indexes on top of the MVs
-- Q7 --> mv_flight_year_summary + index on MV for carrier_key
-- Q8 --> mv_flight_year_summary + index on MV for route+year
-- Q12 --> mv_delayed_flights + index on MV for tail_number+date_key
-- Q13 --> mv_delayed_flights + index on MV for tail_number+date_key
-- Q15 --> mv_carrier_airport_year + index on MV for carrier+airport+year


-- Confirm all 3 MVs exist
SELECT matviewname
FROM pg_matviews;

-- Record current size before adding indexes
SELECT pg_size_pretty(pg_database_size(current_database())) AS db_size; --> RESULT: 6965 MB


-- STEP 1) Creating indexes on the MVs

-- Index 1 on mv_flight_year_summary — for Q7 
-- Scanning only relevant carrier rows
-- 
CREATE INDEX idx_mv_fys_carrier_year
ON mv_flight_year_summary (carrier_key, year);

-- Index 2 on mv_flight_year_summary — for Q8
-- Supporting year filter and route grouping 
CREATE INDEX idx_mv_fys_year_route
ON mv_flight_year_summary (year, origin_airport_key, dest_airport_key);

SELECT pg_size_pretty(pg_relation_size('idx_mv_fys_carrier_year')) AS idx_carrier_year_size; --> 200 kB
SELECT pg_size_pretty(pg_relation_size('idx_mv_fys_year_route'))   AS idx_year_route_size; --> 584 kB



-- Index 3 on mv_delayed_flights — for Q12 and Q13
-- With this index, planner uses a Nested loop + index probe strategy like in Phase 1
CREATE INDEX idx_mv_df_tail_date
ON mv_delayed_flights (tail_number, date_key);

-- Also another index 4 on date_key alone to support the WHERE clause filter "date_key BETWEEN start AND end" on outer side of self-join
CREATE INDEX idx_mv_df_date
ON mv_delayed_flights (date_key);

SELECT pg_size_pretty(pg_relation_size('idx_mv_df_tail_date')) AS idx_tail_date_size;		--> 199 MB
SELECT pg_size_pretty(pg_relation_size('idx_mv_df_date'))      AS idx_date_size;			--> 92 MB



-- Index 5 on mv_carrier_airport_year — for Q15
-- index on (carrier_key, origin_airport_key, year) turns each lookup into direct index probe on tiny MV
CREATE INDEX idx_mv_cay_carrier_airport_year
ON mv_carrier_airport_year (carrier_key, origin_airport_key, year);

SELECT pg_size_pretty(pg_relation_size('idx_mv_cay_carrier_airport_year')) AS idx_cay_size;	 --> 128 kB


-- All indexes on MVs
SELECT
    indexname,
    tablename,
    pg_size_pretty(pg_relation_size(indexname::regclass)) AS size
FROM pg_indexes
WHERE tablename IN (
    'mv_flight_year_summary',
    'mv_delayed_flights',
    'mv_carrier_airport_year'
)
ORDER BY pg_relation_size(indexname::regclass) DESC;

-- Total index size on MVs										--> RESULT: 292 MB
SELECT pg_size_pretty(
    pg_relation_size('idx_mv_fys_carrier_year') +
    pg_relation_size('idx_mv_fys_year_route') +
    pg_relation_size('idx_mv_df_tail_date') +
    pg_relation_size('idx_mv_df_date') +
    pg_relation_size('idx_mv_cay_carrier_airport_year')
) AS total_mv_index_size;

-- Total size of MVs + indexes on MVs combined					--> RESULT: 1310 MB
SELECT pg_size_pretty(
    pg_relation_size('mv_flight_year_summary') +
    pg_relation_size('mv_delayed_flights') +
    pg_relation_size('mv_carrier_airport_year') +
    pg_relation_size('idx_mv_fys_carrier_year') +
    pg_relation_size('idx_mv_fys_year_route') +
    pg_relation_size('idx_mv_df_tail_date') +
    pg_relation_size('idx_mv_df_date') +
    pg_relation_size('idx_mv_cay_carrier_airport_year')
) AS total_combined_size;

-- Combined size as percentage of database						--> RESULT: 18 % out of whole DB
SELECT ROUND(100.0 * (
    pg_relation_size('mv_flight_year_summary') +
    pg_relation_size('mv_delayed_flights') +
    pg_relation_size('mv_carrier_airport_year') +
    pg_relation_size('idx_mv_fys_carrier_year') +
    pg_relation_size('idx_mv_fys_year_route') +
    pg_relation_size('idx_mv_df_tail_date') +
    pg_relation_size('idx_mv_df_date') +
    pg_relation_size('idx_mv_cay_carrier_airport_year')
) / pg_database_size(current_database()), 1) AS combined_pct_of_db;




-- STEP 2) Verifying that indexes are used 
-- Same procedure as in Phase 1 step 3
-- Everything written in doc file
SET enable_seqscan = off;
EXPLAIN (ANALYZE, BUFFERS, FORMAT TEXT) <mv rewrite query>;
SET enable_seqscan = on;
EXPLAIN (ANALYZE, BUFFERS, FORMAT TEXT) <mv rewrite query>;

																

SET enable_seqscan = off;
EXPLAIN (ANALYZE, BUFFERS, FORMAT TEXT)
SELECT c.carrier_code, c.carrier_name
FROM dim_carrier c
WHERE NOT EXISTS (
    SELECT 1 FROM dim_airport o
    WHERE o.airport_code = ANY(ARRAY['ATL','ORD','DFW','DEN','LAX'])
      AND NOT EXISTS (
          SELECT 1 FROM mv_carrier_airport_year m
          WHERE m.carrier_key = c.carrier_key
            AND m.origin_airport_key = o.airport_key
            AND m.year = 2023))
ORDER BY c.carrier_code;


SET enable_seqscan = on;
EXPLAIN (ANALYZE, BUFFERS, FORMAT TEXT)
SELECT c.carrier_code, c.carrier_name
FROM dim_carrier c
WHERE NOT EXISTS (
    SELECT 1 FROM dim_airport o
    WHERE o.airport_code = ANY(ARRAY['ATL','ORD','DFW','DEN','LAX'])
      AND NOT EXISTS (
          SELECT 1 FROM mv_carrier_airport_year m
          WHERE m.carrier_key = c.carrier_key
            AND m.origin_airport_key = o.airport_key
            AND m.year = 2023))
ORDER BY c.carrier_code;




-- STEP 3) Measure execution times for all 5 queries		
SET work_mem = '256MB';
SET enable_seqscan = on;
<mv rewrite query>;   -- warm up 1
<mv rewrite query>;   -- warm up 2
EXPLAIN (ANALYZE, BUFFERS, FORMAT TEXT) <mv rewrite query>;   -- timed 1
EXPLAIN (ANALYZE, BUFFERS, FORMAT TEXT) <mv rewrite query>;   -- timed 2
EXPLAIN (ANALYZE, BUFFERS, FORMAT TEXT) <mv rewrite query>;   -- timed 3

-- Q7: 24.579 ms
-- Q8: 104.787 ms
-- Q12: 98.939 ms
-- Q13: 10393.376 ms
-- Q15: 1.412 ms

SET enable_mergejoin = off;
SET enable_nestloop = off;
EXPLAIN (ANALYZE, BUFFERS, FORMAT TEXT) <Q13 mv rewrite>;
RESET enable_mergejoin; RESET enable_nestloop;

-- Q13 result with HASH JOIN --> 5339.289 ms


	
-- STEP 4) Recording space and build cost

-- Size of each MV								--> RESULT: 1015 MB, 2560 kB, 152 kB
SELECT matviewname,
       pg_size_pretty(pg_relation_size(matviewname::regclass)) AS size
FROM pg_matviews
ORDER BY pg_relation_size(matviewname::regclass) DESC;

-- Size of each index on the MVs				--> RESULT: 199 MB, 92 MB, 200 kB, 128 kB
SELECT indexname, tablename,
       pg_size_pretty(pg_relation_size(indexname::regclass)) AS size
FROM pg_indexes
WHERE tablename IN ('mv_flight_year_summary',
                    'mv_delayed_flights',
                    'mv_carrier_airport_year')
ORDER BY pg_relation_size(indexname::regclass) DESC;

-- Combined total (MVs + their indexes) as % of DB			--> RESULT: 18%
SELECT ROUND(100.0 * (
    pg_relation_size('mv_flight_year_summary') +
    pg_relation_size('mv_delayed_flights') +
    pg_relation_size('mv_carrier_airport_year') +
    pg_relation_size('idx_mv_fys_carrier_year') +
    pg_relation_size('idx_mv_df_tail_date') +
    pg_relation_size('idx_mv_df_date') +
    pg_relation_size('idx_mv_cay_carrier_airport_year')
) / pg_database_size(current_database()), 1) AS combined_pct_of_db;


-- Q8 plans showed the planner never used "idx_mv_fys_year_route", it used "idx_mv_fys_carrier_year"
-- should drop it and re-measure Q8
DROP INDEX idx_mv_fys_year_route;

-- Q8 after drop: 55.9 ms, no regression vs ~90 ms before
-- Index removed per the project rule "use only indexes which are useful".



-- STEP 5) Phase 4 cost model and overall conclusion
-- In the doc file!

-- Build cost - indexes:
DROP INDEX idx_mv_fys_carrier_year;
CREATE INDEX idx_mv_fys_carrier_year
ON mv_flight_year_summary (carrier_key, year);	-- 0.11s

DROP INDEX idx_mv_df_tail_date;
CREATE INDEX idx_mv_df_tail_date
ON mv_delayed_flights (tail_number, date_key);	-- 1.55 min

DROP INDEX idx_mv_df_date;
CREATE INDEX idx_mv_df_date
ON mv_delayed_flights (date_key);				-- 19.9 s

DROP INDEX idx_mv_cay_carrier_airport_year;
CREATE INDEX idx_mv_cay_carrier_airport_year
ON mv_carrier_airport_year (carrier_key, origin_airport_key, year); -- 0.06 s

-- Build cost - MVs
REFRESH MATERIALIZED VIEW mv_flight_year_summary;	-- 39.5 s
REFRESH MATERIALIZED VIEW mv_delayed_flights;		-- 3.41 min
REFRESH MATERIALIZED VIEW mv_carrier_airport_year;	-- 3.6 s


------------------------------------------------------------------------- PHASE 5 - FULL DATABASE ------------------------------------------------------------------

-- STEP 1) Dropping the optimization structure
DROP INDEX IF EXISTS idx_mv_fys_carrier_year;
DROP INDEX IF EXISTS idx_mv_df_tail_date;
DROP INDEX IF EXISTS idx_mv_df_date;
DROP INDEX IF EXISTS idx_mv_cay_carrier_airport_year;

DROP MATERIALIZED VIEW IF EXISTS mv_flight_year_summary;
DROP MATERIALIZED VIEW IF EXISTS mv_delayed_flights;
DROP MATERIALIZED VIEW IF EXISTS mv_carrier_airport_year;

-- Verify if structures are present
SELECT matviewname FROM pg_matviews;
SELECT indexname FROM pg_indexes WHERE tablename = 'fact_flights';



-- STEP 2) Inserting the other .csv data

-- Check content of staging files
SELECT COUNT(*) FROM staging_flights;   -- must be 0
-- Then import the .csv into staging flights

-- Verifying that import landed 
SELECT COUNT(*), MIN(flight_date), MAX(flight_date) FROM staging_flights;

-- Run load_any_year.sql

-- Check wich years are present
SELECT d.year, COUNT(*) FROM fact_flights f
JOIN dim_date d ON d.date_key = f.date_key
GROUP BY d.year ORDER BY d.year;



-- STEP 3) Verify Integrity

-- Total
SELECT COUNT(*) FROM fact_flights; -- 58.6M

-- Per year — nine rows, no gaps, no duplicates
SELECT d.year, COUNT(*) AS flights
FROM fact_flights f JOIN dim_date d ON d.date_key = f.date_key
GROUP BY d.year ORDER BY d.year;

-- Dimension growth
SELECT COUNT(*) FROM dim_date;      -- expect ~3100+
SELECT COUNT(*) FROM dim_carrier;   -- was 15, expect ~25
SELECT COUNT(*) FROM dim_airport;   -- was 355, expect ~390

-- STEP 4) VACUUM ANALYZE
VACUUM ANALYZE fact_flights; -- takes 1.73 secs
ANALYZE dim_date;	-- takes 62 milisecs
ANALYZE dim_carrier;	-- takes 41 milisecs
ANALYZE dim_airport;	-- takes 40 milisecs

-- STEP 5) Recording new sizes
-- Recording the new sizes
SELECT pg_size_pretty(pg_relation_size('fact_flights'))       AS fact_size,	--7173 MB
       pg_size_pretty(pg_database_size(current_database()))    AS db_size;  -- 19 GB


-- STEP 6) Baseline 5 queries on 58.6M rows (no structures)

SET work_mem = '256MB';
SET enable_seqscan = on;

-- Setting statement timeout - Q13 and Q15 could run for very long time
SET statement_timeout = '15min';

-- Order: Q8, Q7, Q12, Q13, Q15 (painful ones last)
-- using EXPLAIN ANALYZE
-- one warm up and two timed runs
-- Take queries from phase 0
-- Results in doc file

EXPLAIN (ANALYZE, BUFFERS, FORMAT TEXT)
SELECT c.carrier_code, c.carrier_name
FROM dim_carrier c
WHERE NOT EXISTS (
  SELECT 1 FROM dim_airport o
  WHERE o.airport_code = ANY(ARRAY['ATL','ORD','DFW','DEN','LAX'])
    AND NOT EXISTS (
      SELECT 1 FROM fact_flights f
      JOIN dim_date d ON d.date_key = f.date_key
      WHERE f.carrier_key = c.carrier_key
        AND f.origin_airport_key = o.airport_key
        AND d.year = 2023))
ORDER BY c.carrier_code;



-- STEP 7) Rebuilding the structures on 58.6M rows
-- Construct MVs from phase 3 -> 3 of them
-- Construct the 4 indexes on MVs from phase 4 -> "idx_mv_fys_year_route" remains dropped
SET work_mem = '256MB';

-- MV1 took 52.3 seconds to build
-- MV2 took 3.31 minutes to build
-- Mv3 took 14.1 seconds to build

-- idx_mv_fys_carrier_key took 0.04 seconds to build
-- idx_mv_df_tail_date took 3.31 minutes to build
-- idx_mv_df_date took 45.8 seconds to build
-- idx_mv_cay_carrier_airport_year took 0.40 seconds to build

-- Measuring sizes and row counts
SELECT matviewname,
       pg_size_pretty(pg_relation_size(matviewname::regclass)) AS size
FROM pg_matviews
ORDER BY pg_relation_size(matviewname::regclass) DESC;

-- rows count in MVs
SELECT 'mv_flight_year_summary'  AS mv, COUNT(*) FROM mv_flight_year_summary
UNION ALL
SELECT 'mv_delayed_flights',           COUNT(*) FROM mv_delayed_flights
UNION ALL
SELECT 'mv_carrier_airport_year',      COUNT(*) FROM mv_carrier_airport_year;

SELECT indexname,
       pg_size_pretty(pg_relation_size(indexname::regclass)) AS size
FROM pg_indexes
WHERE tablename IN ('mv_flight_year_summary','mv_delayed_flights','mv_carrier_airport_year');

SELECT ROUND(100.0 * (
    pg_relation_size('mv_flight_year_summary') +
    pg_relation_size('mv_delayed_flights') +
    pg_relation_size('mv_carrier_airport_year') +
    pg_relation_size('idx_mv_fys_carrier_year') +
    pg_relation_size('idx_mv_df_tail_date') +
    pg_relation_size('idx_mv_df_date') +
    pg_relation_size('idx_mv_cay_carrier_airport_year')
) / pg_database_size(current_database()), 1) AS combined_pct_of_db; 	-- 28.5% of DB

ANALYZE mv_flight_year_summary;
ANALYZE mv_delayed_flights;
ANALYZE mv_carrier_airport_year;


-- STEP 8) Remeasuring 5 queries with the optimization structures using EXPLAIN ANALYZE
-- Using Phase 3 MV rewrites queries (not originals)
-- For Q13 can also test to force using HASH JOIN for better performance as seen in Phase 4
-- Results in doc file
SET work_mem = '256MB';
SET enable_seqscan = on;


-- STEP 9) Refreshing cost
-- Refresh also rebuilds the indexes on each MV
REFRESH MATERIALIZED VIEW mv_flight_year_summary; -- 59.4 seconds
REFRESH MATERIALIZED VIEW mv_delayed_flights; -- 7.15 minutes
REFRESH MATERIALIZED VIEW mv_carrier_airport_year; -- 15.1 seconds
-- Total refresh cost:    504 s  (8.4 min)


------------------------------------------------------------------------- PHASE 6 - FRAGMENTATION ------------------------------------------------------------------

-- Look doc file for info and description
-- Two possibilities
-- In this case PARTITIONING mv_delayed_flights

-- First we must remove the MV and the indexes on it
DROP INDEX IF EXISTS idx_mv_df_tail_date;
DROP INDEX IF EXISTS idx_mv_df_date;
DROP MATERIALIZED VIEW IF EXISTS mv_delayed_flights;

-- STEP 1)
-- Creating the MV again as a table so we can partition it by date_key
CREATE TABLE mv_delayed_flights (
    flight_id           INT,
    tail_number         VARCHAR(20),
    date_key            INT NOT NULL,
    carrier_key         INT,
    origin_airport_key  INT,
    dest_airport_key    INT,
    flight_number       INT,
    arr_delay           NUMERIC,
    dep_delay           NUMERIC,
    crs_dep_time        SMALLINT,
    crs_arr_time        SMALLINT
) PARTITION BY RANGE (date_key);
-- Partition key must be NOT NULL

-- STEP 2)
-- Creating one partition per year
-- Bounds are inclusive-from, exclusive-to
CREATE TABLE mv_df_2017 PARTITION OF mv_delayed_flights
    FOR VALUES FROM (20170101) TO (20180101);
CREATE TABLE mv_df_2018 PARTITION OF mv_delayed_flights
    FOR VALUES FROM (20180101) TO (20190101);
CREATE TABLE mv_df_2019 PARTITION OF mv_delayed_flights
    FOR VALUES FROM (20190101) TO (20200101);
CREATE TABLE mv_df_2020 PARTITION OF mv_delayed_flights
    FOR VALUES FROM (20200101) TO (20210101);
CREATE TABLE mv_df_2021 PARTITION OF mv_delayed_flights
    FOR VALUES FROM (20210101) TO (20220101);
CREATE TABLE mv_df_2022 PARTITION OF mv_delayed_flights
    FOR VALUES FROM (20220101) TO (20230101);
CREATE TABLE mv_df_2023 PARTITION OF mv_delayed_flights
    FOR VALUES FROM (20230101) TO (20240101);
CREATE TABLE mv_df_2024 PARTITION OF mv_delayed_flights
    FOR VALUES FROM (20240101) TO (20250101);
CREATE TABLE mv_df_2025 PARTITION OF mv_delayed_flights
    FOR VALUES FROM (20250101) TO (20260101);

-- STEP 3)
-- Populating into partitioned table mv_delayed_flights
INSERT INTO mv_delayed_flights
SELECT flight_id, tail_number, date_key, carrier_key,
       origin_airport_key, dest_airport_key, flight_number,
       arr_delay, dep_delay, crs_dep_time, crs_arr_time
FROM fact_flights
WHERE tail_number IS NOT NULL;
-- It has been built in 6 minutes and 48 seconds!

-- STEP 4)
-- Creating the indexes on the partitioned table --> Indexes propagated automatically to every partition
-- Alltogheter 18 physical indexes! 9 partitions X 2
CREATE INDEX idx_mv_df_tail_date
ON mv_delayed_flights (tail_number, date_key);
-- time taken to build : 8 minutes and 58 seconds

CREATE INDEX idx_mv_df_date
ON mv_delayed_flights (date_key);
-- time taken to build: 1 minute and 18 seconds
-- idx_mv_df_date is now arguably redundant, 
-- since pruning already restricts by date_key.

-- STEP 5)
-- ANALYZING mv_delayed_flights
ANALYZE mv_delayed_flights;

-- STEP 6) 
-- Verifying pruning works
EXPLAIN (ANALYZE, BUFFERS)
SELECT COUNT(*) FROM mv_delayed_flights
WHERE date_key BETWEEN 20230101 AND 20231231;
-- It works --> It does a Parallel sequential scan on mv_df_2023! Not all partitions

-- STEP 7)
-- Verifying correctness
-- Must match the number of rows the definition selects
SELECT COUNT(*) FROM mv_delayed_flights; 
SELECT COUNT(*) FROM fact_flights WHERE tail_number IS NOT NULL;
-- numbers both match

-- STEP 8) Measuring Q12 and Q13 on Partitioned table
-- Using Phase 3/4 rewrites
-- One warm-up, two timed runs
SET work_mem = '256MB';
SET enable_seqscan = on;


SET enable_mergejoin = off;
SET enable_nestloop = off;


-- STEP 9) Per-partition maintenance

-- Reloading fully the mv (Equivalent to REFRESH)
TRUNCATE mv_delayed_flights;

INSERT INTO mv_delayed_flights
SELECT flight_id, tail_number, date_key, carrier_key,
       origin_airport_key, dest_airport_key, flight_number,
       arr_delay, dep_delay, crs_dep_time, crs_arr_time
FROM fact_flights
WHERE tail_number IS NOT NULL;
-- Should be slower than UNPARTITIONED REFRESH
-- To INSERT it took 13 minutes and 56 seconds
ANALYZE mv_delayed_flights;


-- STEP 9.2) Reloading a single partition
-- Realistic scenario - One year's data CORRECTED or RE-RECEIVED
TRUNCATE mv_df_2025;

INSERT INTO mv_delayed_flights
SELECT flight_id, tail_number, date_key, carrier_key,
       origin_airport_key, dest_airport_key, flight_number,
       arr_delay, dep_delay, crs_dep_time, crs_arr_time
FROM fact_flights
WHERE tail_number IS NOT NULL
  AND date_key BETWEEN 20250101 AND 20251231;
-- It took 1 minute and 55 seconds
ANALYZE mv_df_2025;


-- Full reload (TRUNCATE + INSERT all):        836 s  (13 min 56 s)
-- Single partition reload (mv_df_2025):       115 s  (1 min 55 s)
-- Ratio:                                      7.3× faster

