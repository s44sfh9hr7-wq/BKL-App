-- The event visibility policy is the sole SELECT gate. An old blanket
-- authenticated policy made rows visible even when the parent BKL was private.
DO $guard$
BEGIN
 IF NOT EXISTS (
   SELECT 1 FROM pg_policy
   WHERE polrelid='public.bkl_qr_tokens'::regclass
     AND polname='bkl_qr_tokens_event_visibility' AND polcmd='r'
 ) THEN RAISE EXCEPTION 'Missing parent-event QR read policy'; END IF;
END;
$guard$;
DROP POLICY IF EXISTS bkl_qr_authenticated_resolve ON public.bkl_qr_tokens;
