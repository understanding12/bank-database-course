-- Аналитические индексы. Влияние измерено отдельно в reports/benchmark.json.
CREATE INDEX IF NOT EXISTS idx_ledger_account_recent ON ledger_entry(account_id,entry_id DESC);
CREATE INDEX IF NOT EXISTS idx_schedule_due ON payment_schedule(due_date);
CREATE INDEX IF NOT EXISTS idx_application_account_recent ON loan_application(account_id,created_at DESC,application_id DESC);
