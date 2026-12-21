-- Correct current-year net income sign in the balance sheet calculation.
-- Revenue is positive; COGS and expenses must reduce net income.
DO $fix$
DECLARE
  v_definition text;
BEGIN
  v_definition := pg_get_functiondef('public.financial_get_reports(date,date)'::regprocedure);
  IF position('then debit-credit' in v_definition) = 0 THEN
    RAISE EXCEPTION 'Expected net-income expression not found; refusing to patch an unexpected function definition.';
  END IF;
  v_definition := replace(v_definition, 'then debit-credit', 'then credit-debit');
  EXECUTE v_definition;
END;
$fix$;
