CREATE INDEX IF NOT EXISTS idx_application_account_recent ON loan_application USING btree (account_id, created_at DESC, application_id DESC);
CREATE INDEX IF NOT EXISTS idx_ledger_account_recent ON ledger_entry USING btree (account_id, entry_id DESC);
CREATE INDEX IF NOT EXISTS idx_schedule_due ON payment_schedule USING btree (due_date);
CREATE INDEX IF NOT EXISTS idx_ledger_operation ON ledger_entry USING btree (operation_id);
CREATE INDEX IF NOT EXISTS idx_payment_schedule ON payment USING btree (schedule_id);
CREATE INDEX IF NOT EXISTS idx_schedule_loan ON payment_schedule USING btree (loan_id);
CREATE INDEX IF NOT EXISTS idx_session_expiry ON app_session USING btree (expires_at);
CREATE INDEX IF NOT EXISTS idx_session_user ON app_session USING btree (user_id);
