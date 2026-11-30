BEGIN;

CREATE TABLE public.briskers_website_appointment_requests (
  business_id uuid NOT NULL REFERENCES briskers.businesses(id) ON DELETE CASCADE,
  gmail_message_id text NOT NULL,
  booking_operation_id uuid NOT NULL DEFAULT gen_random_uuid(),
  submission_reference text,
  received_at timestamptz NOT NULL,
  request jsonb NOT NULL CHECK (jsonb_typeof(request) = 'object'),
  PRIMARY KEY (business_id, gmail_message_id),
  UNIQUE (business_id, submission_reference)
);

CREATE INDEX briskers_website_appointment_recent
  ON public.briskers_website_appointment_requests
  (business_id, received_at DESC, gmail_message_id DESC);

ALTER TABLE public.briskers_website_appointment_requests ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON public.briskers_website_appointment_requests FROM PUBLIC, anon, authenticated, service_role;
GRANT SELECT ON public.briskers_website_appointment_requests TO authenticated;
GRANT INSERT ON public.briskers_website_appointment_requests TO service_role;

CREATE POLICY website_appointment_schedule_access
  ON public.briskers_website_appointment_requests
  FOR SELECT TO authenticated
  USING (briskers.can(business_id, 'schedule.manage'));

CREATE FUNCTION public.briskers_receive_website_appointment(
  p_business_id uuid, p_gmail_message_id text, p_submission_reference text,
  p_received_at timestamptz, p_request jsonb
) RETURNS void
LANGUAGE sql
SECURITY INVOKER
SET search_path = ''
AS $function$
  INSERT INTO public.briskers_website_appointment_requests
    (business_id, gmail_message_id, submission_reference, received_at, request)
  VALUES (p_business_id, p_gmail_message_id, p_submission_reference, p_received_at, p_request)
  ON CONFLICT DO NOTHING;
$function$;

REVOKE ALL ON FUNCTION public.briskers_receive_website_appointment(uuid, text, text, timestamptz, jsonb)
  FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.briskers_receive_website_appointment(uuid, text, text, timestamptz, jsonb)
  TO service_role;

CREATE TABLE public.briskers_website_appointment_import_state (
  business_id uuid PRIMARY KEY REFERENCES briskers.businesses(id) ON DELETE CASCADE,
  through_seconds bigint NOT NULL CHECK (through_seconds > 0)
);

ALTER TABLE public.briskers_website_appointment_import_state ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON public.briskers_website_appointment_import_state FROM PUBLIC, anon, authenticated, service_role;
GRANT SELECT, INSERT, UPDATE ON public.briskers_website_appointment_import_state TO service_role;

CREATE FUNCTION public.briskers_advance_website_appointment_import(
  p_business_id uuid, p_through_seconds bigint
) RETURNS void
LANGUAGE sql
SECURITY INVOKER
SET search_path = ''
AS $function$
  INSERT INTO public.briskers_website_appointment_import_state AS state
    (business_id, through_seconds)
  VALUES (p_business_id, p_through_seconds)
  ON CONFLICT (business_id) DO UPDATE
  SET through_seconds = greatest(state.through_seconds, excluded.through_seconds);
$function$;

REVOKE ALL ON FUNCTION public.briskers_advance_website_appointment_import(uuid, bigint)
  FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.briskers_advance_website_appointment_import(uuid, bigint)
  TO service_role;

COMMIT;
