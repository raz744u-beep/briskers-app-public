BEGIN;

CREATE FUNCTION public.briskers_sync_local_appointment_job_v1(
  p_business_id uuid,
  p_appointment_id uuid,
  p_job_id uuid,
  p_create_job boolean,
  p_expected_row_version bigint
) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $function$
DECLARE
  appointment briskers.appointments;
  job briskers.jobs;
  bundle jsonb;
BEGIN
  IF auth.uid() IS NULL THEN
    RAISE EXCEPTION 'Authentication required' USING ERRCODE = '42501';
  END IF;
  PERFORM briskers.require_permission(p_business_id, 'schedule.manage');
  PERFORM briskers.require_permission(p_business_id, 'jobs.create');
  IF p_appointment_id IS NULL OR p_job_id IS NULL OR p_create_job IS NULL THEN
    RAISE EXCEPTION 'Appointment and job identities are required' USING ERRCODE = '22023';
  END IF;

  SELECT * INTO appointment FROM briskers.appointments
  WHERE business_id = p_business_id AND id = p_appointment_id FOR UPDATE;
  IF NOT FOUND THEN
    RETURN jsonb_build_object('status', 'conflict', 'reason', 'appointment_missing');
  END IF;

  bundle := briskers.sync_appointment_bundle_v1(p_business_id, p_appointment_id);
  IF bundle IS NULL THEN
    RETURN jsonb_build_object('status', 'conflict', 'reason', 'appointment_unavailable');
  END IF;
  IF appointment.job_id = p_job_id AND appointment.status IN ('arrived', 'finished') THEN
    RETURN jsonb_build_object('status', 'applied', 'job_id', p_job_id, 'appointment', bundle);
  END IF;
  IF appointment.row_version IS DISTINCT FROM p_expected_row_version OR
     appointment.job_id IS NOT NULL OR appointment.status NOT IN ('confirmed', 'tentative') THEN
    RETURN jsonb_build_object('status', 'conflict', 'reason', 'appointment_changed', 'server', bundle);
  END IF;

  IF p_create_job THEN
    PERFORM public.briskers_create_job(
      p_business_id, appointment.customer_id, appointment.vehicle_id,
      coalesce(nullif(btrim(appointment.title), ''), 'Service job'),
      appointment.description, p_job_id
    );
    IF appointment.employee_id IS NOT NULL THEN
      PERFORM public.briskers_set_primary_job_employee(
        p_business_id, p_job_id, appointment.employee_id
      );
    END IF;
  ELSE
    SELECT * INTO job FROM briskers.jobs
    WHERE business_id = p_business_id AND id = p_job_id FOR UPDATE;
    IF NOT FOUND THEN
      -- An existing job created offline can arrive on a later replay.
      RETURN jsonb_build_object('status', 'deferred', 'reason', 'job_not_on_server');
    END IF;
    IF job.customer_id IS DISTINCT FROM appointment.customer_id OR
       job.vehicle_id IS DISTINCT FROM appointment.vehicle_id THEN
      RETURN jsonb_build_object('status', 'conflict', 'reason', 'job_identity_changed');
    END IF;
  END IF;

  UPDATE briskers.appointments
  SET job_id = p_job_id, status = 'arrived', updated_at = clock_timestamp(),
      row_version = row_version + 1
  WHERE business_id = p_business_id AND id = p_appointment_id;

  RETURN jsonb_build_object(
    'status', 'applied', 'job_id', p_job_id,
    'appointment', briskers.sync_appointment_bundle_v1(p_business_id, p_appointment_id)
  );
END;
$function$;

REVOKE ALL ON FUNCTION public.briskers_sync_local_appointment_job_v1(uuid, uuid, uuid, boolean, bigint)
  FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.briskers_sync_local_appointment_job_v1(uuid, uuid, uuid, boolean, bigint)
  TO authenticated;

COMMIT;
