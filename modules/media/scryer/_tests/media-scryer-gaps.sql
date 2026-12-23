-- SQLite 0.21.15. Bind :title; run read-only on a snapshot. No URLs or keys.
-- An old hot timestamp need not mean no walks: unchanged values aren't rewritten.
SELECT d.key_name,v.scope_id,v.value_json,v.updated_at
FROM settings_values v JOIN settings_definitions d ON d.id=v.setting_definition_id
WHERE d.key_name IN ('acquisition.convergence_resume_after','acquisition.convergence_hot_resume_after','acquisition.convergence_seeded_at')
 OR (d.key_name='indexer.routing' AND v.scope_id IN
     (SELECT library_id FROM titles WHERE id=:title UNION SELECT facet FROM titles WHERE id=:title));

-- Compare affected and covered titles. Active status does not imply monitored.
-- The one-time seed can write every provider without a run. Compare receipt
-- timestamps with the seed marker and the prior 14 days of last_search_at.
SELECT t.library_id,t.facet,t.monitored,t.status,t.deleted_at,t.created_at,
 w.media_type,w.status AS wanted_status,count(DISTINCT e.id) AS episodes,
 min(w.last_search_at),max(w.last_search_at),min(r.searched_at),max(r.searched_at)
FROM titles t LEFT JOIN episodes e ON e.title_id=t.id AND e.monitored
 LEFT JOIN wanted_items w ON w.episode_id=e.id AND w.title_id=t.id
 LEFT JOIN scope_indexer_coverage r ON r.scope_key='episode:'||e.id
WHERE t.id=:title GROUP BY t.id,w.media_type,w.status;

-- First nonempty routing object (library before facet) is an allowlist.
-- Compare remaining quota across ALL shards for each account, not indexer_api_quotas.
WITH cfg AS (
 SELECT id,coalesce(nullif(trim(managed_parent_config_id),''),id)||
        coalesce(':'||nullif(trim(managed_child_key),''),'') AS dest
 FROM indexers WHERE is_enabled AND enable_auto_search
), q AS (
 SELECT *,row_number() OVER(PARTITION BY account_quota_key ORDER BY julianday(quota_observed_at) DESC) AS n
 FROM upstream_scheduler_states WHERE quota_observed_at IS NOT NULL
)
SELECT cfg.id,cfg.dest,b.disabled_until,c.cooldown_until,q.quota_observed_at,q.quota_reset_at,
 q.api_current,q.api_max,
 CASE WHEN julianday(q.quota_observed_at)>julianday('now','-24 hours') AND
 (q.quota_reset_at IS NULL OR julianday(q.quota_reset_at)>julianday('now')) AND q.api_max>0
 THEN max(0,1.0-coalesce(q.api_current,0)*1.0/q.api_max) END AS fresh_remaining,
 s.last_decision,s.updated_at,s.admitted_count,s.deferred_count,s.skipped_count
FROM cfg LEFT JOIN q ON q.account_quota_key=cfg.id AND q.n=1
 LEFT JOIN upstream_scheduler_states s ON s.account_quota_key=cfg.id AND s.rss_request_key=''
 LEFT JOIN upstream_destination_cooldowns c ON c.destination_key=cfg.dest
 LEFT JOIN indexer_system_backoffs b ON b.indexer_id=cfg.id;

-- Presence is not fingerprint equality. Compare last_search_at before/after
-- a known cycle. Observer runs have no strategy_state and are not holds.
WITH scopes AS (
 SELECT 'episode:'||e.id AS k,w.status,w.last_search_at,e.air_date,
 julianday(e.air_date)>julianday('now','-14 days') OR julianday(t.created_at)>julianday('now','-3 days') AS hot
 FROM episodes e JOIN titles t ON t.id=e.title_id JOIN collections c ON c.id=e.collection_id AND c.title_id=t.id
 LEFT JOIN wanted_items w ON w.episode_id=e.id AND w.title_id=e.title_id
 WHERE e.title_id=:title AND e.monitored AND t.monitored AND t.deleted_at IS NULL
 UNION ALL SELECT 'collection:'||id,NULL,NULL,NULL,NULL FROM collections WHERE title_id=:title
)
SELECT scopes.*,i.id AS provider,r.searched_at,
 (SELECT max(created_at) FROM indexer_search_runs x WHERE x.coverage_scope_key=k
  AND x.indexer_id=i.id AND x.strategy_state IS NOT NULL) AS last_linked_background,
 (SELECT max(created_at) FROM indexer_search_runs x WHERE x.scope_key=k
  AND x.indexer_id=i.id AND x.strategy_state IS NULL) AS last_other
FROM scopes CROSS JOIN indexers i LEFT JOIN scope_indexer_coverage r ON r.scope_key=k AND r.indexer_id=i.id
WHERE i.is_enabled AND i.enable_auto_search ORDER BY k,i.id;
