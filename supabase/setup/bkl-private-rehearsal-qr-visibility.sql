-- QR rows inherit the linked BKL's existing row-level visibility.
CREATE POLICY bkl_qr_tokens_event_visibility ON public.bkl_qr_tokens AS RESTRICTIVE FOR SELECT TO public
 USING (EXISTS (SELECT 1 FROM public.bkl_event_state e WHERE e.id=bkl_qr_tokens.event_id));
CREATE POLICY bkl_qr_scans_event_visibility ON public.bkl_qr_scans AS RESTRICTIVE FOR SELECT TO public
 USING (EXISTS (SELECT 1 FROM public.bkl_event_state e WHERE e.id=bkl_qr_scans.event_id));