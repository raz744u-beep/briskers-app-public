import { createAppointmentImportHandler } from "../../../tools/appointment_email_import/edge_handler.mjs";

Deno.serve(createAppointmentImportHandler((name: string) => Deno.env.get(name)));
