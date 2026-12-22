ALTER TABLE public.bkl_event_state ENABLE TRIGGER bkl_event_change_mail_capture;
UPDATE bkl_event_mail.runtime_control SET enabled=true WHERE singleton;
