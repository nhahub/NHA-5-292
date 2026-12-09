-- ============================================================================
-- NYC 311 Graduation Project - ADDITIONAL SQL Analysis (DuckDB)
-- Continues the original script (queries 1-10). Table: nyc_311
-- Includes: Yearly YoY, Weekday/Hourly/Seasonality patterns, Status mix,
-- Resolution-time buckets & percentiles, SLA coverage, Descriptors, ZIP/City,
-- Pareto, Channel mix, Instant closures, Outliers, Rolling avg, Heat seasonality,
-- Night noise, and 2 extra views.
-- NOTE: thresholds like HAVING COUNT(*) >= 1000 are sized for the full 15M rows.
-- ============================================================================

-- 11. Yearly Trend & Year-over-Year (YoY) Growth
WITH y AS (
  SELECT
    created_year,
    COUNT(*) AS cases_count,
    ROUND(MEDIAN(CASE WHEN resolution_time_hours >= 0 THEN resolution_time_hours END), 2) AS median_hours,
    ROUND(AVG(CAST(is_sla_breached AS DOUBLE)) * 100, 2) AS sla_breach_pct
  FROM nyc_311
  WHERE created_year IS NOT NULL
  GROUP BY created_year
)
SELECT
  created_year,
  cases_count,
  LAG(cases_count) OVER (ORDER BY created_year) AS prev_year_cases,
  ROUND((cases_count - LAG(cases_count) OVER (ORDER BY created_year)) * 100.0
        / NULLIF(LAG(cases_count) OVER (ORDER BY created_year), 0), 2) AS yoy_growth_pct,
  median_hours,
  sla_breach_pct
FROM y
ORDER BY created_year;

-- 12. Day-of-Week Pattern (Weekday vs Weekend)
SELECT
  isodow(created_date)  AS dow_num,          -- 1 = Monday ... 7 = Sunday
  dayname(created_date) AS day_name,
  CASE WHEN isodow(created_date) >= 6 THEN 'Weekend' ELSE 'Weekday' END AS day_type,
  COUNT(*) AS total_cases,
  ROUND(COUNT(*) * 100.0 / SUM(COUNT(*)) OVER (), 2) AS share_pct,
  ROUND(MEDIAN(CASE WHEN resolution_time_hours >= 0 THEN resolution_time_hours END), 2) AS median_hours
FROM nyc_311
WHERE created_date IS NOT NULL
GROUP BY 1, 2, 3
ORDER BY dow_num;

-- 13. Hour-of-Day Pattern (When do people complain?) with Peak Rank
SELECT
  hour(created_date) AS hour_of_day,
  COUNT(*) AS total_cases,
  ROUND(COUNT(*) * 100.0 / SUM(COUNT(*)) OVER (), 2) AS share_pct,
  RANK() OVER (ORDER BY COUNT(*) DESC) AS peak_rank
FROM nyc_311
WHERE created_date IS NOT NULL
GROUP BY 1
ORDER BY hour_of_day;

-- 14. Seasonality Index by Calendar Month (100 = average month)
WITH m AS (
  SELECT created_month, COUNT(*) AS total_cases
  FROM nyc_311
  WHERE created_month IS NOT NULL
  GROUP BY created_month
)
SELECT
  created_month,
  total_cases,
  ROUND(total_cases * 100.0 / SUM(total_cases) OVER (), 2) AS share_pct,
  ROUND(total_cases * 100.0 / AVG(total_cases) OVER (), 1) AS seasonality_index
FROM m
ORDER BY created_month;

-- 15. Case Status Breakdown (Open / Closed / Pending ...)
SELECT
  COALESCE(NULLIF(TRIM(status), ''), 'UNKNOWN') AS status,
  COUNT(*) AS total_cases,
  ROUND(COUNT(*) * 100.0 / SUM(COUNT(*)) OVER (), 4) AS share_pct,
  ROUND(MEDIAN(CASE WHEN resolution_time_hours >= 0 THEN resolution_time_hours END), 2) AS median_hours
FROM nyc_311
GROUP BY 1
ORDER BY total_cases DESC;

-- 16. Resolution Time Buckets with Cumulative % (distribution shape)
WITH b AS (
  SELECT
    CASE
      WHEN resolution_time_hours < 1     THEN '1) < 1 hour'
      WHEN resolution_time_hours < 6     THEN '2) 1 - 6 hours'
      WHEN resolution_time_hours < 24    THEN '3) 6 - 24 hours'
      WHEN resolution_time_hours < 72    THEN '4) 1 - 3 days'
      WHEN resolution_time_hours < 168   THEN '5) 3 - 7 days'
      WHEN resolution_time_hours < 720   THEN '6) 1 - 4 weeks'
      WHEN resolution_time_hours < 2160  THEN '7) 1 - 3 months'
      ELSE '8) 3+ months'
    END AS resolution_bucket
  FROM nyc_311
  WHERE resolution_time_hours >= 0
)
SELECT
  resolution_bucket,
  COUNT(*) AS total_cases,
  ROUND(COUNT(*) * 100.0 / SUM(COUNT(*)) OVER (), 2) AS share_pct,
  ROUND(SUM(COUNT(*)) OVER (ORDER BY resolution_bucket) * 100.0 / SUM(COUNT(*)) OVER (), 2) AS cumulative_pct
FROM b
GROUP BY resolution_bucket
ORDER BY resolution_bucket;

-- 17. Resolution Time Percentiles (Overall + per Agency with >= 1,000 cases)
SELECT
  'ALL' AS agency,
  COUNT(*) AS total_cases,
  ROUND(QUANTILE_CONT(resolution_time_hours, 0.50), 2) AS p50_hours,
  ROUND(QUANTILE_CONT(resolution_time_hours, 0.75), 2) AS p75_hours,
  ROUND(QUANTILE_CONT(resolution_time_hours, 0.90), 2) AS p90_hours,
  ROUND(QUANTILE_CONT(resolution_time_hours, 0.95), 2) AS p95_hours,
  ROUND(QUANTILE_CONT(resolution_time_hours, 0.99), 2) AS p99_hours
FROM nyc_311
WHERE resolution_time_hours >= 0
UNION ALL
SELECT
  agency,
  COUNT(*),
  ROUND(QUANTILE_CONT(resolution_time_hours, 0.50), 2),
  ROUND(QUANTILE_CONT(resolution_time_hours, 0.75), 2),
  ROUND(QUANTILE_CONT(resolution_time_hours, 0.90), 2),
  ROUND(QUANTILE_CONT(resolution_time_hours, 0.95), 2),
  ROUND(QUANTILE_CONT(resolution_time_hours, 0.99), 2)
FROM nyc_311
WHERE resolution_time_hours >= 0 AND agency IS NOT NULL
GROUP BY agency
HAVING COUNT(*) >= 1000
ORDER BY p90_hours DESC;

-- 18. SLA Coverage vs. SLA Breach by Agency
--     (only cases with a due_date can be judged against an SLA)
SELECT
  agency,
  COUNT(*) AS total_cases,
  COUNT(due_date) AS cases_with_due_date,
  ROUND(COUNT(due_date) * 100.0 / COUNT(*), 2) AS sla_coverage_pct,
  SUM(CAST(is_sla_breached AS INTEGER)) FILTER (WHERE due_date IS NOT NULL) AS breached_cases,
  ROUND(SUM(CAST(is_sla_breached AS INTEGER)) FILTER (WHERE due_date IS NOT NULL) * 100.0
        / NULLIF(COUNT(due_date), 0), 2) AS breach_pct_of_covered
FROM nyc_311
WHERE agency IS NOT NULL
GROUP BY agency
ORDER BY total_cases DESC;

-- 19. Top 3 Descriptors inside each of the Top 5 Complaint Types
WITH top_types AS (
  SELECT complaint_type
  FROM nyc_311
  WHERE complaint_type IS NOT NULL AND TRIM(complaint_type) != ''
  GROUP BY complaint_type
  ORDER BY COUNT(*) DESC
  LIMIT 5
),
d AS (
  SELECT
    complaint_type,
    descriptor,
    COUNT(*) AS total_cases,
    ROUND(COUNT(*) * 100.0 / SUM(COUNT(*)) OVER (PARTITION BY complaint_type), 2) AS share_within_type_pct,
    DENSE_RANK() OVER (PARTITION BY complaint_type ORDER BY COUNT(*) DESC) AS descriptor_rank
  FROM nyc_311
  WHERE complaint_type IN (SELECT complaint_type FROM top_types)
    AND descriptor IS NOT NULL
  GROUP BY complaint_type, descriptor
)
SELECT * FROM d
WHERE descriptor_rank <= 3
ORDER BY complaint_type, descriptor_rank;

-- 20. Top 10 ZIP Codes (Volume, Share %, Median Hours, Most Common Complaint)
SELECT
  incident_zip,
  COUNT(*) AS total_cases,
  ROUND(COUNT(*) * 100.0 / SUM(COUNT(*)) OVER (), 2) AS share_pct,
  ROUND(MEDIAN(CASE WHEN resolution_time_hours >= 0 THEN resolution_time_hours END), 2) AS median_hours,
  MODE(complaint_type) AS most_common_complaint
FROM nyc_311
WHERE incident_zip IS NOT NULL
GROUP BY incident_zip
ORDER BY total_cases DESC
LIMIT 10;

-- 21. Top 10 Cities (with Borough and Most Common Complaint)
SELECT
  UPPER(TRIM(city)) AS city,
  MODE(borough) AS borough,
  COUNT(*) AS total_cases,
  ROUND(COUNT(*) * 100.0 / SUM(COUNT(*)) OVER (), 2) AS share_pct,
  MODE(complaint_type) AS most_common_complaint
FROM nyc_311
WHERE city IS NOT NULL AND TRIM(city) != ''
GROUP BY 1
ORDER BY total_cases DESC
LIMIT 10;

-- 22. Pareto Analysis: Which Complaint Types make up 80% of the volume?
WITH c AS (
  SELECT complaint_type, COUNT(*) AS total_cases
  FROM nyc_311
  WHERE complaint_type IS NOT NULL AND TRIM(complaint_type) != ''
  GROUP BY complaint_type
),
r AS (
  SELECT
    complaint_type,
    total_cases,
    total_cases * 100.0 / SUM(total_cases) OVER () AS pct_share,
    SUM(total_cases) OVER (ORDER BY total_cases DESC, complaint_type) * 100.0
      / SUM(total_cases) OVER () AS cumulative_pct,
    ROW_NUMBER() OVER (ORDER BY total_cases DESC, complaint_type) AS rank_num
  FROM c
)
SELECT
  rank_num,
  complaint_type,
  total_cases,
  ROUND(pct_share, 2) AS pct_share,
  ROUND(cumulative_pct, 2) AS cumulative_pct,
  CASE WHEN cumulative_pct - pct_share < 80 THEN 'Vital few (first 80%)' ELSE 'Long tail' END AS pareto_group
FROM r
ORDER BY rank_num;

-- 23. Borough x Channel Mix (% of each borough's cases)
SELECT
  COALESCE(NULLIF(TRIM(borough), ''), 'UNKNOWN') AS borough,
  COUNT(*) AS total_cases,
  ROUND(COUNT(*) FILTER (WHERE channel_type = 'ONLINE') * 100.0 / COUNT(*), 2) AS online_pct,
  ROUND(COUNT(*) FILTER (WHERE channel_type = 'PHONE')  * 100.0 / COUNT(*), 2) AS phone_pct,
  ROUND(COUNT(*) FILTER (WHERE channel_type = 'MOBILE') * 100.0 / COUNT(*), 2) AS mobile_pct,
  ROUND(COUNT(*) FILTER (WHERE channel_type NOT IN ('ONLINE','PHONE','MOBILE')
                            OR channel_type IS NULL)    * 100.0 / COUNT(*), 2) AS other_unknown_pct
FROM nyc_311
GROUP BY 1
ORDER BY total_cases DESC;

-- 24. Agency x Channel Mix (Top 10 Agencies by volume)
WITH top_agencies AS (
  SELECT agency FROM nyc_311 WHERE agency IS NOT NULL
  GROUP BY agency ORDER BY COUNT(*) DESC LIMIT 10
)
SELECT
  agency,
  COUNT(*) AS total_cases,
  ROUND(COUNT(*) FILTER (WHERE channel_type = 'ONLINE') * 100.0 / COUNT(*), 2) AS online_pct,
  ROUND(COUNT(*) FILTER (WHERE channel_type = 'PHONE')  * 100.0 / COUNT(*), 2) AS phone_pct,
  ROUND(COUNT(*) FILTER (WHERE channel_type = 'MOBILE') * 100.0 / COUNT(*), 2) AS mobile_pct,
  ROUND(COUNT(*) FILTER (WHERE channel_type NOT IN ('ONLINE','PHONE','MOBILE')
                            OR channel_type IS NULL)    * 100.0 / COUNT(*), 2) AS other_unknown_pct
FROM nyc_311
WHERE agency IN (SELECT agency FROM top_agencies)
GROUP BY agency
ORDER BY total_cases DESC;

-- 25. Instant Closures (resolution = 0 hours / under 1 hour) by Agency
--     High values may indicate auto-closure or administrative closing, not real fixes.
SELECT
  agency,
  COUNT(*) AS total_cases,
  SUM(CASE WHEN resolution_time_hours = 0 THEN 1 ELSE 0 END) AS zero_hour_cases,
  ROUND(SUM(CASE WHEN resolution_time_hours = 0 THEN 1 ELSE 0 END) * 100.0 / COUNT(*), 2) AS zero_hour_pct,
  ROUND(SUM(CASE WHEN resolution_time_hours >= 0 AND resolution_time_hours < 1 THEN 1 ELSE 0 END) * 100.0 / COUNT(*), 2) AS under_1h_pct
FROM nyc_311
WHERE agency IS NOT NULL
GROUP BY agency
HAVING COUNT(*) >= 1000
ORDER BY zero_hour_pct DESC;

-- 26. Extreme Outliers: Cases that took more than 1 year (8,760 hours) to close
SELECT
  agency,
  COUNT(*) AS total_cases,
  COUNT(*) FILTER (WHERE resolution_time_hours > 8760) AS over_1_year_cases,
  ROUND(COUNT(*) FILTER (WHERE resolution_time_hours > 8760) * 100.0 / COUNT(*), 2) AS over_1_year_pct,
  ROUND(MAX(resolution_time_hours) / 24.0, 1) AS max_days
FROM nyc_311
WHERE agency IS NOT NULL AND resolution_time_hours >= 0
GROUP BY agency
HAVING COUNT(*) >= 1000
ORDER BY over_1_year_pct DESC;

-- 27. Monthly Volume with Rolling 3-Month Average and Running Total
WITH m AS (
  SELECT created_year, created_month, COUNT(*) AS cases_count
  FROM nyc_311
  WHERE created_year IS NOT NULL AND created_month IS NOT NULL
  GROUP BY created_year, created_month
)
SELECT
  created_year,
  created_month,
  cases_count,
  ROUND(AVG(cases_count) OVER (ORDER BY created_year, created_month
        ROWS BETWEEN 2 PRECEDING AND CURRENT ROW), 0) AS rolling_3m_avg,
  SUM(cases_count) OVER (ORDER BY created_year, created_month) AS running_total
FROM m
ORDER BY created_year, created_month;

-- 28. Top 10 Complaint Types: Count per Year and Growth (first year -> last year)
WITH top_types AS (
  SELECT complaint_type
  FROM nyc_311
  WHERE complaint_type IS NOT NULL AND TRIM(complaint_type) != ''
  GROUP BY complaint_type ORDER BY COUNT(*) DESC LIMIT 10
),
t AS (
  SELECT
    complaint_type,
    COUNT(*) FILTER (WHERE created_year = 2020) AS y2020,
    COUNT(*) FILTER (WHERE created_year = 2021) AS y2021,
    COUNT(*) FILTER (WHERE created_year = 2022) AS y2022,
    COUNT(*) FILTER (WHERE created_year = 2023) AS y2023,
    COUNT(*) FILTER (WHERE created_year = 2024) AS y2024
  FROM nyc_311
  WHERE complaint_type IN (SELECT complaint_type FROM top_types)
  GROUP BY complaint_type
)
SELECT
  *,
  ROUND((y2024 - y2020) * 100.0 / NULLIF(y2020, 0), 2) AS growth_2020_to_2024_pct
FROM t
ORDER BY (y2020 + y2021 + y2022 + y2023 + y2024) DESC;

-- 29. Peak Month in Each Year
WITH m AS (
  SELECT created_year, created_month, COUNT(*) AS cases_count
  FROM nyc_311
  WHERE created_year IS NOT NULL AND created_month IS NOT NULL
  GROUP BY created_year, created_month
),
r AS (
  SELECT *, ROW_NUMBER() OVER (PARTITION BY created_year ORDER BY cases_count DESC) AS rn
  FROM m
)
SELECT created_year, created_month AS peak_month, cases_count
FROM r
WHERE rn = 1
ORDER BY created_year;

-- 30. Night-time Noise (10 PM - 6 AM) by Borough
SELECT
  COALESCE(NULLIF(TRIM(borough), ''), 'UNKNOWN') AS borough,
  COUNT(*) AS noise_cases,
  SUM(CASE WHEN hour(created_date) >= 22 OR hour(created_date) < 6 THEN 1 ELSE 0 END) AS night_noise_cases,
  ROUND(SUM(CASE WHEN hour(created_date) >= 22 OR hour(created_date) < 6 THEN 1 ELSE 0 END) * 100.0 / COUNT(*), 2) AS night_noise_pct
FROM nyc_311
WHERE complaint_type LIKE 'Noise - %'
GROUP BY 1
ORDER BY noise_cases DESC;

-- 31. Heat / Hot Water Complaints Seasonality (share of cases by month)
SELECT
  created_month,
  COUNT(*) AS heat_cases,
  ROUND(COUNT(*) * 100.0 / SUM(COUNT(*)) OVER (), 2) AS share_of_heat_pct
FROM nyc_311
WHERE complaint_type ILIKE 'HEAT%'
  AND created_month IS NOT NULL
GROUP BY created_month
ORDER BY created_month;

-- 32. Agency Scorecard (Rank by Volume vs. Rank by Speed)
SELECT
  agency,
  COUNT(*) AS total_cases,
  RANK() OVER (ORDER BY COUNT(*) DESC) AS volume_rank,
  ROUND(MEDIAN(CASE WHEN resolution_time_hours >= 0 THEN resolution_time_hours END), 2) AS median_hours,
  RANK() OVER (ORDER BY MEDIAN(CASE WHEN resolution_time_hours >= 0 THEN resolution_time_hours END)) AS speed_rank,  -- 1 = fastest
  ROUND(AVG(CAST(is_sla_breached AS DOUBLE)) * 100, 2) AS sla_breach_pct
FROM nyc_311
WHERE agency IS NOT NULL
GROUP BY agency
HAVING COUNT(*) >= 1000
ORDER BY volume_rank;

-- 33. Extra Reusable Views
CREATE OR REPLACE VIEW v_nyc_311_hourly_profile AS
SELECT
  isodow(created_date) AS dow_num,
  dayname(created_date) AS day_name,
  hour(created_date)   AS hour_of_day,
  complaint_type,
  COUNT(*) AS total_cases
FROM nyc_311
WHERE created_date IS NOT NULL
GROUP BY 1, 2, 3, 4;

CREATE OR REPLACE VIEW v_nyc_311_agency_scorecard AS
SELECT
  agency,
  agency_name,
  COUNT(*) AS total_cases,
  ROUND(MEDIAN(CASE WHEN resolution_time_hours >= 0 THEN resolution_time_hours END), 2) AS median_hours,
  ROUND(QUANTILE_CONT(CASE WHEN resolution_time_hours >= 0 THEN resolution_time_hours END, 0.9), 2) AS p90_hours,
  ROUND(SUM(CASE WHEN resolution_time_hours = 0 THEN 1 ELSE 0 END) * 100.0 / COUNT(*), 2) AS zero_hour_pct,
  ROUND(AVG(CAST(is_sla_breached AS DOUBLE)) * 100, 2) AS sla_breach_pct
FROM nyc_311
WHERE agency IS NOT NULL
GROUP BY agency, agency_name;
