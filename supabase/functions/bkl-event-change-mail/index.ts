import nodemailer from "nodemailer";
import {createWorker} from "./worker.mjs";

Deno.serve(createWorker({
  // The SQL global switch, per-event release and the Edge environment flags all default closed.
  env:(key)=>Deno.env.get(key)||"",
  fetchRpc:fetch,
  createTransport:(options)=>nodemailer.createTransport(options),
}));
