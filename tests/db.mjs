// Applies all migrations to an embedded Postgres and checks who may do what. No Docker needed:
//   npm install --no-save --prefix /tmp/pglite @electric-sql/pglite   (any folder outside the repo)
//   cp tests/db.mjs /tmp/pglite/ && MIGRATIONS=$PWD/supabase/migrations/ node /tmp/pglite/db.mjs
import { PGlite } from "@electric-sql/pglite";
import { pg_trgm } from "@electric-sql/pglite/contrib/pg_trgm";
import { moddatetime } from "@electric-sql/pglite/contrib/moddatetime";
import fs from "node:fs";
const dir = process.env.MIGRATIONS;
const db = new PGlite({ extensions: { pg_trgm, moddatetime } });
await db.exec(`
set search_path to public, extensions; create role anon; create role authenticated; create role service_role bypassrls;
create schema auth; create schema extensions; create schema realtime;
create table auth.users(id uuid primary key default gen_random_uuid(), email text);
create function auth.uid() returns uuid language sql stable as $$ select nullif(current_setting('request.jwt.claims',true)::jsonb->>'sub','')::uuid $$;
create table realtime.messages(topic text, extension text, event text, payload jsonb, private boolean, id serial);
alter table realtime.messages enable row level security;
create function realtime.topic() returns text language sql stable as $$ select current_setting('realtime.topic',true) $$;
create function realtime.send(payload jsonb, event text, topic text, private boolean default true) returns void language sql as $$ insert into realtime.messages(topic,extension,event,payload,private) values(topic,'broadcast',event,payload,private) $$;
grant usage on schema public, auth, realtime, extensions to anon, authenticated, service_role;
grant all on realtime.messages to anon, authenticated; grant usage on all sequences in schema realtime to anon, authenticated;
alter default privileges in schema public grant all on tables to anon, authenticated, service_role;
alter default privileges in schema public grant execute on functions to anon, authenticated, service_role;
`);
const files = fs.readdirSync(dir).filter((f) => f.endsWith(".sql")).sort();
for (const f of files) { try { await db.exec(fs.readFileSync(dir + f, "utf8")); } catch (e) { console.log("MIGRATION FAILED", f, e.message, e.position ?? ""); process.exit(1); } }
console.log("migrations ok:", files.length);
const q = async (s, p) => (await db.query(s, p)).rows;
const A = "00000000-0000-0000-0000-00000000000a", B = "00000000-0000-0000-0000-00000000000b", C = "00000000-0000-0000-0000-00000000000c";
await db.exec(`reset role;
insert into auth.users values('${A}','full@x.de'),('${B}','tr@x.de'),('${C}','guest@x.de');
insert into translation_editors(user_id,language_code) values('${A}','*'),('${B}','tr');
insert into languages(code,name_in_en) values('ar','A'),('de','D'),('tr','T'),('translit','Tl'),('en','E'),('fa','F'),('ur','U');`);
const cols = (await q(`select column_name from information_schema.columns where table_name='duas' and is_nullable='NO' and column_default is null and is_identity='NO'`)).map((r) => r.column_name);
console.log("required duas columns", cols);
const ins = (slug) => `insert into duas(slug,type,popular,recommended_recitation_times) values('${slug}','dua',false,'[]')`;
await db.exec(ins("one")); await db.exec(ins("two"));
await db.exec(`insert into dua_infos(dua_id,language_code,title) values(1,'translit','Dua One'),(1,'tr','Bir');
insert into dua_lines(dua_id,line_number,type,begin_of_section) values(1,1,'SUPPLICATION',false),(1,2,'SUPPLICATION',false),(1,3,'INSTRUCTION',false);
insert into dua_line_texts(dua_line_id,language_code,text) values(1,'ar','a1'),(2,'ar','a2'),(1,'tr','t1');
insert into reciters(full_name_tl,full_name_ar,profile_image_url) values('R','R','x');`);
const rc = (await q(`select column_name,data_type from information_schema.columns where table_name='dua_recitations' and is_nullable='NO' and column_default is null and is_identity='NO'`));
await db.exec(`insert into dua_recitations(${rc.map((r) => r.column_name)}) values(${rc.map((r) => (/int/.test(r.data_type) ? 1 : r.column_name === 'reciter_id' || r.column_name === 'dua_id' ? 1 : "'x'"))})`);
const rec = (await q(`select uuid from dua_recitations`))[0].uuid;
await db.exec(`insert into dua_lines_has_recitations(dua_line_id,dua_recitation_uuid,start_time_in_ms) values(1,'${rec}',0),(2,'${rec}',500)`);
let bad = 0;
const as = async (who, sql, p) => {
  await db.exec(`set role ${who ? "authenticated" : "anon"}; select set_config('request.jwt.claims','${who ? JSON.stringify({ sub: who, role: "authenticated" }) : '{"role":"anon"}'}',false);`);
  try { return await q(sql, p); } catch (e) { return "ERR " + e.message; } finally { await db.exec("reset role; select set_config('request.jwt.claims','',false)"); }
};
const ok = (name, c, got) => { if (!c) bad++; console.log(c ? "ok  " : "FAIL", name, c ? "" : JSON.stringify(got)); };
const fails = async (name, who, sql, re) => { const r = await as(who, sql); ok(name, typeof r === "string" && re.test(r), r); };
const works = async (name, who, sql, t = () => true) => { const r = await as(who, sql); ok(name, typeof r !== "string" && t(r), r); return r; };
// reports
await works("guest reports", null, `select report_error('one',2,'tr','Hier fehlt etwas','me@x.de')`);
await works("guest reports german", null, `select report_error('one',null,'de','Anderer Fehler')`);
await fails("too short", null, `select report_error('one',2,'tr','x')`, /invalid text/);
await fails("guest cannot read reports", null, `select * from error_reports`, /permission denied/);
await fails("user cannot insert directly", C, `insert into error_reports(dua_slug) values('x')`, /permission denied/);
await works("full sees both with address", A, `select * from list_reports()`, (r) => r.length === 2 && r.some((x) => x.user_email));
await works("tr editor sees own, no address", B, `select * from list_reports()`, (r) => r.length === 1 && !r[0].user_email && Number(r[0].line_number) === 2);
await fails("user cannot list", C, `select * from list_reports()`, /not allowed/);
await fails("tr cannot resolve de", B, `select resolve_report(2,'done')`, /not allowed/);
await works("tr resolves tr", B, `select resolve_report(1,'done')`);
await works("views", null, `select count_dua_view('one')`); ok("counted", Number((await q("select page_views from duas where slug='one'"))[0].page_views) === 1);
// live
await works("create room", C, `insert into live_reading_sessions(user_id,code,name) values('${C}','ABCDE','Saal') returning id`);
await fails("other user is not host", B, `select set_live_state('ABCDE','one',2)`, /not the owner/);
await fails("guest is not host", null, `select set_live_state('ABCDE','one',2)`, /permission denied/);
await works("host", C, `select set_live_state('abcde','one',2)`);
await works("room is live", null, `select * from get_live_reading_room('abcde')`, (r) => r[0].is_live && r[0].current_verse === 2 && r[0].dua_slug === "one" && r[0].dua_title.translit === "Dua One");
ok("sent", (await q("select * from realtime.messages"))[0]?.payload.verse === 2);
await db.exec("select set_config('realtime.topic','room:ABCDE',false)");
await fails("guest cannot broadcast", null, `insert into realtime.messages(topic,extension) values('room:ABCDE','broadcast')`, /row-level security/);
await works("guest can be counted", null, `insert into realtime.messages(topic,extension) values('room:ABCDE','presence')`);
await works("guest listens", null, `select * from realtime.messages`, (r) => r.length === 2);
await works("end", C, `select end_live('ABCDE')`); await works("ended", null, `select * from get_live_reading_room('abcde')`, (r) => !r[0].is_live);
// admin
await works("tr saves tr", B, `select save_dua('one','[{"line_id":1,"language_code":"tr","old":"t1","text":"t1b"},{"line_id":2,"language_code":"tr","old":"","text":"t2"}]','[]','[]',null,'Grund')`, (r) => r[0].save_dua === 2);
await fails("stale text", B, `select save_dua('one','[{"line_id":1,"language_code":"tr","old":"t1","text":"zz"}]')`, /conflict/);
await fails("tr cannot save ar", B, `select save_dua('one','[{"line_id":1,"language_code":"ar","old":"a1","text":"zz"}]')`, /not allowed/);
await fails("tr cannot set lines", B, `select save_dua('one','[]','[]','[{"id":1,"type":"INSTRUCTION","begin_of_section":true}]')`, /not allowed/);
await fails("foreign line", A, `select save_dua('two','[{"line_id":1,"language_code":"ar","old":"a1","text":"zz"}]')`, /unknown line/);
await works("full saves all", A, `select save_dua('one','[]','[{"language_code":"tr","old":{"title":"Bir"},"title":"Bir!","description":"d","seo_description":""}]','[{"id":1,"type":"SUPPLICATION","begin_of_section":true,"repetitions_number":3}]','{"narrator":"imam-ali","tags":["a","b"]}','alles')`, (r) => r[0].save_dua === 3);
await works("history tr", B, `select * from list_history('one')`, (r) => { const s = r.find((x) => x.reason === "Grund"); return s && s.total === 2 && s.actor === "tr" && r.every((x) => x.changes.every((c) => c.language === "tr")); });
const h = await works("history full", A, `select * from list_history()`, (r) => r.length > 2);
await fails("history guest", C, `select * from list_history()`, /not allowed/);
const ch = h.find?.((x) => x.reason === "Grund").changes.find((c) => c.action === "update");
await works("restore", B, `select restore_change(${ch.id})`); ok("restored", (await q("select text from dua_line_texts where dua_line_id=1 and language_code='tr'"))[0].text === "t1");
await fails("restore twice", B, `select restore_change(${ch.id})`, /conflict/);
await works("insert line", A, `select insert_dua_line('one',1,'SUPPLICATION')`);
await works("move", A, `select move_dua_line(1,1)`);
ok("moved", JSON.stringify((await q("select id from dua_lines where dua_id=1 order by line_number")).map((r) => Number(r.id))) === "[4,1,2,3]", await q("select id,line_number from dua_lines"));
await works("swap back", A, `select move_dua_line(1,-1)`); await works("delete", A, `select delete_dua_line(4,'weg')`);
ok("numbers closed", JSON.stringify(await q("select id::int,line_number::int n from dua_lines where dua_id=1 order by 2")) === '[{"id":1,"n":1},{"id":2,"n":2},{"id":3,"n":3}]');
await works("move with times", A, `select move_dua_line(1,1)`);
ok("times stay", JSON.stringify(await q("select dua_line_id::int l,start_time_in_ms::int s from dua_lines_has_recitations order by 1")) === '[{"l":1,"s":500},{"l":2,"s":0}]', await q("select * from dua_lines_has_recitations"));
await fails("tr cannot delete", B, `select delete_dua_line(2)`, /not allowed/);
console.log(JSON.stringify((await works("overview", B, `select * from admin_overview()`, (r) => r.length === 2))[0]));
// start times; line 1 is at 500, line 2 at 0, line 3 has none
const times = (list, reason = "null") => `select save_start_times('${rec}','${JSON.stringify(list)}',${reason})`;
const stored = async () => JSON.stringify(await q("select dua_line_id::int l,start_time_in_ms::int s from dua_lines_has_recitations order by 1"));
await fails("tr cannot set times", B, times([{ line_id: 1, old: 500, ms: 1 }]), /not allowed/);
await fails("guest cannot set times", null, times([{ line_id: 1, old: 500, ms: 1 }]), /permission denied/);
await fails("negative time", A, times([{ line_id: 1, old: 500, ms: -1 }]), /invalid start time/);
await fails("line of another dua", A, times([{ line_id: 99, old: null, ms: 1 }]), /unknown line/);
await fails("unknown recording", A, `select save_start_times('${A}','[]')`, /unknown recitation/);
await fails("stale time undoes all", A, times([{ line_id: 1, old: 500, ms: 7 }, { line_id: 2, old: 9, ms: 8 }]), /conflict/);
await fails("time set by someone else", A, times([{ line_id: 1, old: null, ms: 7 }]), /conflict/);
ok("nothing changed", (await stored()) === '[{"l":1,"s":500},{"l":2,"s":0}]', await stored());
await works("change, add, remove, keep", A, times([{ line_id: 1, old: 500, ms: null }, { line_id: 2, old: 0, ms: 1200 }, { line_id: 3, old: null, ms: 0 }], "'Zeiten'"), (r) => r[0].save_start_times === 3);
ok("times saved", (await stored()) === '[{"l":2,"s":1200},{"l":3,"s":0}]', await stored());
await works("same time is no change", A, times([{ line_id: 2, old: 1200, ms: 1200 }]), (r) => r[0].save_start_times === 0);
await works("times in history", A, `select * from list_history('one')`, (r) => r.find((x) => x.reason === "Zeiten")?.total === 3);
// invitations
await fails("tr cannot invite", B, `select invite_editor('x','{de}')`, /not allowed/);
const tok = (await works("invite", A, `select invite_editor('Ali','{de,fa}') t`))[0].t;
await fails("table closed", C, `select * from editor_invitations`, /permission denied/);
await works("accept", C, `select accept_editor_invitation('${tok}')`); await fails("only once", B, `select accept_editor_invitation('${tok}')`, /not valid/);
await works("editors", A, `select * from list_editors()`, (r) => r.length === 3 && r.find((x) => x.user_id === C).language_codes.join() === "de,fa");
await fails("lock out", A, `select set_editor_languages('${A}','{de}')`, /lock/);
await fails("editor cannot delete account", C, `select delete_own_account()`, /editors/);
await works("revoke", A, `select set_editor_languages('${C}','{}')`);
await fails("guest delete", null, `select delete_own_account()`, /permission denied/);
await works("delete account", C, `select delete_own_account()`);
ok("account and room gone", (await q(`select (select count(*)::int from auth.users where id='${C}') u,(select count(*)::int from live_reading_sessions) r`))[0].u === 0 && (await q("select * from live_reading_sessions")).length === 0);
console.log(bad ? `${bad} FAILED` : "ALL OK");
process.exit(bad ? 1 : 0);
