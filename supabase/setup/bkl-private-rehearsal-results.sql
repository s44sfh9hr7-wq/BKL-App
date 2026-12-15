-- Test results are visible only to the same Orga roles that can see their event.
-- Keep unlinked historical lists readable under the existing account/published policies.
CREATE POLICY bkl_result_events_source_visibility ON public.bkl_result_events
  AS RESTRICTIVE FOR SELECT TO public
  USING (
    source_event_id IS NULL
    OR EXISTS (
      SELECT 1 FROM public.bkl_event_state AS source_event
      WHERE source_event.id = bkl_result_events.source_event_id
    )
  );

-- Enforce the parent restriction even on the independent Master read policy.
CREATE POLICY bkl_result_rows_parent_visibility ON public.bkl_result_rows
  AS RESTRICTIVE FOR SELECT TO public
  USING (
    EXISTS (
      SELECT 1 FROM public.bkl_result_events AS parent_result
      WHERE parent_result.id = bkl_result_rows.result_event_id
    )
  );
