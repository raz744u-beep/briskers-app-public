BEGIN;

CREATE TABLE briskers.appointment_no_show_operations (
  business_id uuid NOT NULL,
  operation_id uuid NOT NULL,
  appointment_id uuid NOT NULL,
  base_version bigint NOT NULL,
  resulting_version bigint,
  PRIMARY KEY (business_id, operation_id)
);

ALTER TABLE briskers.appointment_no_show_operations ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON briskers.appointment_no_show_operations FROM PUBLIC, anon, authenticated;

CREATE FUNCTION public.briskers_sync_offline_appointment_no_show(
  p_business_id uuid,
  p_appointment_id uuid,
  p_operation_id uuid,
  p_base_version bigint
) RETURNS bigint
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $function$
DECLARE
  saved briskers.appointment_no_show_operations;
  appointment briskers.appointments;
  version bigint;
BEGIN
  IF auth.uid() IS NULL THEN
    RAISE EXCEPTION 'Authentication required' USING ERRCODE = '42501';
  END IF;
  PERFORM briskers.require_permission(p_business_id, 'schedule.manage');
  IF p_business_id IS NULL OR p_appointment_id IS NULL OR
     p_operation_id IS NULL OR p_base_version IS NULL THEN
    RAISE EXCEPTION 'Missing no-show operation identity or version' USING ERRCODE = '22023';
  END IF;

  INSERT INTO briskers.appointment_no_show_operations
    (business_id, operation_id, appointment_id, base_version)
  VALUES (p_business_id, p_operation_id, p_appointment_id, p_base_version)
  ON CONFLICT (business_id, operation_id) DO NOTHING;
  SELECT * INTO STRICT saved FROM briskers.appointment_no_show_operations
    WHERE business_id = p_business_id AND operation_id = p_operation_id FOR UPDATE;
  IF saved.appointment_id IS DISTINCT FROM p_appointment_id OR
     saved.base_version IS DISTINCT FROM p_base_version THEN
    RAISE EXCEPTION 'No-show operation does not match its original request' USING ERRCODE = 'PT409';
  END IF;
  IF saved.resulting_version IS NOT NULL THEN RETURN saved.resulting_version; END IF;

  SELECT * INTO appointment FROM briskers.appointments
    WHERE business_id = p_business_id AND id = p_appointment_id FOR UPDATE;
  IF NOT FOUND OR appointment.row_version IS DISTINCT FROM p_base_version OR
     appointment.status NOT IN ('confirmed', 'tentative') OR appointment.job_id IS NOT NULL THEN
    RAISE EXCEPTION 'Appointment changed on another device' USING ERRCODE = 'PT409';
  END IF;

  PERFORM public.briskers_set_appointment_status(p_business_id, p_appointment_id, 'no_show');
  SELECT row_version INTO STRICT version FROM briskers.appointments
    WHERE business_id = p_business_id AND id = p_appointment_id;
  UPDATE briskers.appointment_no_show_operations SET resulting_version = version
    WHERE business_id = p_business_id AND operation_id = p_operation_id;
  RETURN version;
END;
$function$;

REVOKE ALL ON FUNCTION public.briskers_sync_offline_appointment_no_show(uuid, uuid, uuid, bigint)
  FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.briskers_sync_offline_appointment_no_show(uuid, uuid, uuid, bigint)
  TO authenticated;

COMMIT;
