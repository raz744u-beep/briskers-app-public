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

CREATE TABLE public.briskers_website_appointment_alert_devices (
  device_id uuid PRIMARY KEY,
  business_id uuid NOT NULL REFERENCES briskers.businesses(id) ON DELETE CASCADE,
  user_id uuid NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
  registration_token text NOT NULL UNIQUE CHECK (char_length(registration_token) BETWEEN 1 AND 4096)
);

ALTER TABLE public.briskers_website_appointment_alert_devices ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON public.briskers_website_appointment_alert_devices FROM PUBLIC, anon, authenticated, service_role;
GRANT SELECT, INSERT, UPDATE, DELETE ON public.briskers_website_appointment_alert_devices TO authenticated;
GRANT SELECT, DELETE ON public.briskers_website_appointment_alert_devices TO service_role;

CREATE POLICY website_appointment_manage_own_alert_device
  ON public.briskers_website_appointment_alert_devices
  FOR ALL TO authenticated
  USING (user_id = (select auth.uid()))
  WITH CHECK (
    user_id = (select auth.uid()) AND briskers.can(business_id, 'schedule.manage')
  );

CREATE TABLE public.briskers_website_appointment_alert_queue (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  business_id uuid NOT NULL,
  gmail_message_id text NOT NULL,
  device_id uuid NOT NULL REFERENCES public.briskers_website_appointment_alert_devices(device_id) ON DELETE CASCADE,
  available_at timestamptz NOT NULL DEFAULT now(),
  lease uuid,
  attempt_count integer NOT NULL DEFAULT 0,
  FOREIGN KEY (business_id, gmail_message_id)
    REFERENCES public.briskers_website_appointment_requests(business_id, gmail_message_id) ON DELETE CASCADE,
  UNIQUE (business_id, gmail_message_id, device_id)
);

CREATE INDEX website_appointment_alerts_ready
  ON public.briskers_website_appointment_alert_queue (business_id, available_at);

ALTER TABLE public.briskers_website_appointment_alert_queue ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON public.briskers_website_appointment_alert_queue FROM PUBLIC, anon, authenticated, service_role;
GRANT SELECT, INSERT, UPDATE, DELETE ON public.briskers_website_appointment_alert_queue TO service_role;

CREATE FUNCTION briskers.queue_website_appointment_alerts() RETURNS trigger
LANGUAGE plpgsql SECURITY INVOKER SET search_path = ''
AS $function$
BEGIN
  INSERT INTO public.briskers_website_appointment_alert_queue
    (business_id, gmail_message_id, device_id)
  SELECT NEW.business_id, NEW.gmail_message_id, device_id
  FROM public.briskers_website_appointment_alert_devices
  WHERE business_id = NEW.business_id;
  RETURN NEW;
END
$function$;

REVOKE ALL ON FUNCTION briskers.queue_website_appointment_alerts() FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION briskers.queue_website_appointment_alerts() TO service_role;

CREATE TRIGGER queue_website_appointment_alerts
AFTER INSERT ON public.briskers_website_appointment_requests
FOR EACH ROW EXECUTE FUNCTION briskers.queue_website_appointment_alerts();

CREATE FUNCTION public.briskers_claim_website_appointment_alerts(p_business_id uuid)
RETURNS TABLE (id uuid, lease uuid, registration_token text)
LANGUAGE sql SECURITY INVOKER SET search_path = ''
AS $function$
  WITH ready AS (
    SELECT q.id, d.registration_token
    FROM public.briskers_website_appointment_alert_queue q
    JOIN public.briskers_website_appointment_alert_devices d
      ON d.device_id = q.device_id AND d.business_id = q.business_id
    JOIN briskers.memberships m
      ON m.business_id = q.business_id AND m.user_id = d.user_id AND m.active
    LEFT JOIN briskers.permission_overrides o
      ON o.business_id = m.business_id AND o.user_id = m.user_id
      AND o.permission_code = 'schedule.manage'
    WHERE q.business_id = p_business_id AND q.available_at <= now()
      AND (m.role_code = 'owner' OR coalesce(o.allowed, EXISTS (
        SELECT 1 FROM briskers.role_permissions r
        WHERE r.role_code = m.role_code AND r.permission_code = 'schedule.manage'
      )))
    ORDER BY q.available_at, q.id
    LIMIT 10
    FOR UPDATE OF q SKIP LOCKED
  )
  UPDATE public.briskers_website_appointment_alert_queue q
  SET lease = gen_random_uuid(), attempt_count = q.attempt_count + 1,
      available_at = now() + interval '5 minutes'
  FROM ready WHERE q.id = ready.id
  RETURNING q.id, q.lease, ready.registration_token;
$function$;

REVOKE ALL ON FUNCTION public.briskers_claim_website_appointment_alerts(uuid) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.briskers_claim_website_appointment_alerts(uuid) TO service_role;

CREATE FUNCTION public.briskers_finish_website_appointment_alert(
  p_id uuid, p_lease uuid, p_invalid_token text DEFAULT NULL
) RETURNS void
LANGUAGE plpgsql SECURITY INVOKER SET search_path = ''
AS $function$
DECLARE delivered_device uuid;
BEGIN
  DELETE FROM public.briskers_website_appointment_alert_queue
  WHERE id = p_id AND lease = p_lease
  RETURNING device_id INTO delivered_device;

  IF p_invalid_token IS NOT NULL AND delivered_device IS NOT NULL THEN
    DELETE FROM public.briskers_website_appointment_alert_devices
    WHERE device_id = delivered_device AND registration_token = p_invalid_token;
  END IF;
END
$function$;

REVOKE ALL ON FUNCTION public.briskers_finish_website_appointment_alert(uuid, uuid, text) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.briskers_finish_website_appointment_alert(uuid, uuid, text) TO service_role;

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
