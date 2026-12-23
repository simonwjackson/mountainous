"""Scryer workflow state shared by the pipeline and independent deadline monitor."""

# SQL comparisons with missing or malformed dates return NULL. Require a
# positive chain, rather than assuming no detected inversion means success.
STATUS_SQL = '''CASE WHEN status='completed' THEN CASE WHEN
    error_text IS NULL AND julianday(created_at)<=julianday(started_at)
    AND julianday(started_at)<=julianday(completed_at)
    AND julianday(completed_at)<=julianday('now')
    THEN 'completed' ELSE 'failed' END ELSE status END'''
