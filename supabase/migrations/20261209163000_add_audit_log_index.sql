CREATE INDEX IF NOT EXISTS idx_cash_register_audit_log_reg_time
    ON public.cash_register_audit_log (cash_register_id, performed_at DESC);
