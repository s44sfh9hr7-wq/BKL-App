import nodemailer from "nodemailer";
import {createWorker} from "./worker.mjs";

Deno.serve(createWorker({
  // This Beta build is deliberately compiled with delivery locked off.
  env:(key)=>key==="BKL_EVENT_CHANGE_MAIL_ENABLED"?"false":Deno.env.get(key)||"",
  fetchRpc:fetch,
  createTransport:(options)=>nodemailer.createTransport(options),
}));
