-- Для частых и долгих запросов нужен pg_stat_statements.
-- Добавить в shared_preload_libraries, перезапустить PostgreSQL и выполнить:
CREATE EXTENSION IF NOT EXISTS pg_stat_statements;

SELECT query, calls, total_exec_time, mean_exec_time
FROM pg_stat_statements ORDER BY calls DESC LIMIT 10;

SELECT query, calls, total_exec_time, mean_exec_time
FROM pg_stat_statements ORDER BY total_exec_time DESC LIMIT 10;

-- Использование таблиц и индексов.
SELECT relname, seq_scan, idx_scan, n_live_tup FROM pg_stat_user_tables;
SELECT relname, indexrelname, idx_scan FROM pg_stat_user_indexes;

-- Место на диске вместе с индексами.
SELECT relname, pg_size_pretty(pg_total_relation_size(relid)) AS size
FROM pg_stat_user_tables ORDER BY pg_total_relation_size(relid) DESC;
