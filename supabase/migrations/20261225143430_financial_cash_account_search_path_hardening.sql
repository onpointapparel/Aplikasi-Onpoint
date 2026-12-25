-- Pin the function search_path explicitly; the function is immutable and returns a fixed account code mapping.
alter function public.financial_cash_account(text) set search_path = public, pg_temp;
