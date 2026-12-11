import assert from 'node:assert/strict';
import { PGlite } from '@electric-sql/pglite';
import { readFile } from 'node:fs/promises';

const db = new PGlite();
await db.exec(`
  CREATE SCHEMA auth; CREATE SCHEMA briskers;
  CREATE ROLE anon; CREATE ROLE authenticated;
  CREATE FUNCTION auth.uid() RETURNS uuid LANGUAGE sql STABLE
    AS $$ SELECT NULLIF(current_setting('test.uid', true),'')::uuid $$;
  CREATE FUNCTION briskers.require_permission(uuid,text) RETURNS void LANGUAGE plpgsql
    AS $$ BEGIN IF current_setting('test.allow',true) IS DISTINCT FROM 'yes'
    THEN RAISE EXCEPTION 'Access denied' USING ERRCODE='42501'; END IF; END $$;
  CREATE TABLE briskers.appointments(
    business_id uuid, id uuid PRIMARY KEY, job_id uuid, status text, row_version bigint,
    updated_at timestamptz, customer_id uuid, vehicle_id uuid, employee_id uuid,
    title text, description text
  );
  CREATE TABLE briskers.jobs(
    business_id uuid, id uuid PRIMARY KEY, customer_id uuid, vehicle_id uuid,
    title text, description text, status text DEFAULT 'open', employee_id uuid
  );
  CREATE FUNCTION public.briskers_create_job(uuid,uuid,uuid,text,text,uuid)
    RETURNS uuid LANGUAGE sql AS $$
      INSERT INTO briskers.jobs(business_id,customer_id,vehicle_id,title,description,id)
      VALUES ($1,$2,$3,$4,$5,$6) RETURNING id
    $$;
  CREATE FUNCTION public.briskers_set_primary_job_employee(uuid,uuid,uuid)
    RETURNS uuid LANGUAGE sql AS $$
      UPDATE briskers.jobs SET employee_id=$3 WHERE business_id=$1 AND id=$2 RETURNING id
    $$;
  CREATE FUNCTION briskers.sync_appointment_bundle_v1(uuid,uuid)
    RETURNS jsonb LANGUAGE sql STABLE AS $$
      SELECT to_jsonb(a) FROM briskers.appointments a WHERE a.business_id=$1 AND a.id=$2
    $$;
`);
await db.exec(await readFile(new URL('../../../supabase/migrations/20261211205851_local_appointment_job.sql', import.meta.url), 'utf8'));
const id = n => '00000000-0000-4000-8000-' + String(n).padStart(12, '0');
const [business, appointment, customer, vehicle, employee, job, other, foreignBusiness] =
  [1,2,3,4,5,6,7,8].map(id);
const book = async (row, businessId = business) => {
  await db.query(`INSERT INTO briskers.appointments
    (business_id,id,status,row_version,customer_id,vehicle_id,employee_id,title,description)
    VALUES ($1,$2,'confirmed',3,$3,$4,$5,'Service','Oil change')`,
    [businessId,row,customer,vehicle,employee]);
};
await book(appointment);
const sync = async (appointmentId, jobId, create, version=3) =>
  (await db.query(`SELECT public.briskers_sync_local_appointment_job_v1($1,$2,$3,$4,$5) AS result`,
    [business,appointmentId,jobId,create,version])).rows[0].result;
await assert.rejects(sync(appointment,job,true), {code:'42501'});
await db.query("SELECT set_config('test.uid',$1,false)",[id(9)]);
await assert.rejects(sync(appointment,job,true), {code:'42501'});
await db.query("SELECT set_config('test.allow','yes',false)");
assert.equal((await sync(appointment,job,true,2)).status, 'conflict');
assert.equal((await sync(appointment,job,true)).appointment.job_id, job);
assert.equal((await sync(appointment,job,true)).status, 'applied');
assert.equal((await sync(appointment,other,true)).status, 'conflict');
assert.deepEqual((await db.query('SELECT id, employee_id FROM briskers.jobs')).rows, [{id:job,employee_id:employee}]);
await book(other);
assert.equal((await sync(other,id(10),false)).status, 'deferred');
await db.query("UPDATE briskers.jobs SET status='completed' WHERE id=$1",[job]);
assert.equal((await sync(other,job,false)).status, 'applied');
assert.equal((await db.query('SELECT status FROM briskers.jobs WHERE id=$1',[job])).rows[0].status, 'completed');
await book(id(11), foreignBusiness);
assert.equal((await sync(id(11),id(12),true)).reason, 'appointment_missing');
await book(id(13));
await db.query("INSERT INTO briskers.jobs(business_id,id,customer_id,vehicle_id) VALUES($1,$2,$3,$4)",[business,id(14),id(15),vehicle]);
assert.equal((await sync(id(13),id(14),false)).reason, 'job_identity_changed');
assert.equal((await db.query(`SELECT has_function_privilege('anon',
  'public.briskers_sync_local_appointment_job_v1(uuid,uuid,uuid,boolean,bigint)', 'EXECUTE') AS allowed`)).rows[0].allowed, false);
await db.close();
console.log('PASS: local-job RPC authentication, stale versions, stable ID replay, existing completed job, missing job, and tenant isolation');
