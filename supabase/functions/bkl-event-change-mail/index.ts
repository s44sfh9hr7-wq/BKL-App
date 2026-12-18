import nodemailer from "nodemailer";
import {createWorker} from "./worker.mjs";

Deno.serve(createWorker({
  env:(key)=>Deno.env.get(key)||"",
  fetchRpc:fetch,
  createTransport:(options)=>nodemailer.createTransport(options),
}));
