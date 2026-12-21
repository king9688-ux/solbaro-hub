// 솔바로 소통센터 계정 관리 함수
// - status: 최초 관리자 등록이 필요한지 알려줌
// - bootstrap: 사무실 계정이 하나도 없을 때만 첫 솔바로 계정을 만듦
// - signup: 누구나 가입 신청 (계정은 만들어지지만 승인 전에는 소통센터에 들어올 수 없음)
// - create_users / reset_password / delete_user / signup_decide: 솔바로(사무실) 계정만 사용 가능
import { createClient } from "jsr:@supabase/supabase-js@2";

const DOMAIN = "solbaro-hub.app";
const cors = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Headers": "authorization, x-client-info, apikey, content-type",
  "Access-Control-Allow-Methods": "POST, OPTIONS",
};
const json = (b: unknown, s = 200) =>
  new Response(JSON.stringify(b), { status: s, headers: { ...cors, "Content-Type": "application/json" } });

const ID_RE = /^[a-z0-9][a-z0-9_.-]{2,29}$/;
const KIND: Record<string, string> = { "사무실": "office", "대리점": "agency", "제조원": "factory", "물류": "logistics", "물류회사": "logistics", office: "office", agency: "agency", factory: "factory", logistics: "logistics" };

Deno.serve(async (req) => {
  if (req.method === "OPTIONS") return new Response("ok", { headers: cors });
  const admin = createClient(Deno.env.get("SUPABASE_URL")!, Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!, {
    auth: { persistSession: false },
  });
  let body: any = {};
  try { body = await req.json(); } catch { return json({ error: "잘못된 요청" }, 400); }
  const action = body.action;

  const officeCount = async () => {
    const { data } = await admin.from("hub_members").select("user_id, hub_orgs!inner(kind)").eq("hub_orgs.kind", "office").limit(1);
    return data?.length ?? 0;
  };

  async function ensureOrg(name: string, kind: string) {
    const { data: found } = await admin.from("hub_orgs").select("id,kind").eq("name", name).maybeSingle();
    if (found) return found.id as string;
    const { data, error } = await admin.from("hub_orgs").insert({ name, kind }).select("id").single();
    if (error) throw new Error("업체 등록 실패: " + error.message);
    return data.id as string;
  }

  async function makeUser(loginId: string, password: string, orgId: string, name: string) {
    loginId = String(loginId || "").trim().toLowerCase();
    if (!ID_RE.test(loginId)) throw new Error(`아이디 '${loginId}'는 영문 소문자·숫자 3~30자로 만들어 주세요`);
    if (String(password || "").length < 6) throw new Error(`'${loginId}' 비밀번호는 6자 이상이어야 합니다`);
    const { data, error } = await admin.auth.admin.createUser({
      email: `${loginId}@${DOMAIN}`, password, email_confirm: true, user_metadata: { app: "solbaro-hub" },
    });
    if (error) throw new Error(`'${loginId}' 계정 생성 실패: ${error.message.includes("already") ? "이미 있는 아이디" : error.message}`);
    const { error: e2 } = await admin.from("hub_members").insert({ user_id: data.user.id, org_id: orgId, login_id: loginId, name: name || "" });
    if (e2) { await admin.auth.admin.deleteUser(data.user.id); throw new Error(e2.message); }
  }

  try {
    if (action === "status") return json({ needsBootstrap: (await officeCount()) === 0 });

    if (action === "bootstrap") {
      if ((await officeCount()) > 0) return json({ error: "이미 관리자 계정이 있습니다" }, 403);
      const orgId = await ensureOrg(String(body.orgName || "솔바로"), "office");
      await makeUser(body.loginId, body.password, orgId, body.name);
      return json({ ok: true });
    }

    if (action === "signup") {
      const kind = String(body.kind || "");
      if (!["office", "agency", "factory"].includes(kind)) return json({ error: "가입 구분을 골라주세요" }, 400);
      const clip = (v: unknown, n: number) => String(v ?? "").trim().slice(0, n);
      const name = clip(body.name, 40), phone = clip(body.phone, 40), dept = clip(body.dept, 20);
      const orgName = kind === "office" ? "솔바로" : clip(body.orgName, 80);
      const bizNo = clip(body.bizNo, 20);
      const loginId = clip(body.loginId, 30).toLowerCase();
      const password = String(body.password || "");
      if (!name) return json({ error: "이름을 적어주세요" }, 400);
      if (!orgName) return json({ error: "업체명을 적어주세요" }, 400);
      if (!ID_RE.test(loginId)) return json({ error: "아이디는 영문 소문자·숫자 3~30자로 만들어 주세요" }, 400);
      if (password.length < 6) return json({ error: "비밀번호는 6자 이상이어야 합니다" }, 400);
      const { count } = await admin.from("hub_signups").select("id", { count: "exact", head: true }).eq("status", "pending");
      if ((count ?? 0) >= 300) return json({ error: "가입 신청이 너무 많이 밀려 있습니다. 솔바로 사무실에 문의하세요" }, 429);
      // 업체명이나 사업자번호가 등록된 업체와 같으면 미리 연결해 둠 (승인할 때 바꿀 수 있음)
      let orgId: string | null = null;
      if (kind !== "office") {
        const { data: byName } = await admin.from("hub_orgs").select("id").eq("kind", kind).eq("name", orgName).maybeSingle();
        orgId = byName?.id ?? null;
        const digits = bizNo.replace(/\D/g, "");
        if (!orgId && digits.length === 10) {
          const fmt = `${digits.slice(0, 3)}-${digits.slice(3, 5)}-${digits.slice(5)}`;
          const { data: byBiz } = await admin.from("hub_orgs").select("id").eq("kind", kind).in("biz_no", [digits, fmt]).limit(2);
          if (byBiz?.length === 1) orgId = byBiz[0].id;
        }
      }
      const { data, error } = await admin.auth.admin.createUser({
        email: `${loginId}@${DOMAIN}`, password, email_confirm: true, user_metadata: { app: "solbaro-hub" },
      });
      if (error) return json({ error: error.message.includes("already") ? "이미 쓰고 있는 아이디입니다" : "가입하지 못했습니다: " + error.message }, 400);
      const { error: e2 } = await admin.from("hub_signups").insert({
        user_id: data.user.id, login_id: loginId, kind, org_name: orgName, biz_no: bizNo, name, phone, dept, org_id: orgId,
      });
      if (e2) { await admin.auth.admin.deleteUser(data.user.id); return json({ error: "가입하지 못했습니다: " + e2.message }, 400); }
      return json({ ok: true });
    }

    // 이하 솔바로 계정만
    const token = (req.headers.get("Authorization") || "").replace("Bearer ", "");
    const { data: u } = await admin.auth.getUser(token);
    if (!u?.user) return json({ error: "로그인이 필요합니다" }, 401);
    const { data: me } = await admin.from("hub_members").select("org_id, hub_orgs!inner(kind)").eq("user_id", u.user.id).maybeSingle();
    if ((me as any)?.hub_orgs?.kind !== "office") return json({ error: "솔바로 사무실 계정만 할 수 있습니다" }, 403);

    if (action === "create_users") {
      const rows = Array.isArray(body.rows) ? body.rows.slice(0, 100) : [];
      const results: { loginId: string; ok: boolean; error?: string }[] = [];
      for (const r of rows) {
        try {
          const kind = KIND[String(r.kind || "").trim()];
          if (!kind) throw new Error(`'${r.orgName}' 구분은 대리점·제조원·물류·사무실 중 하나여야 합니다`);
          const orgId = await ensureOrg(String(r.orgName || "").trim(), kind);
          await makeUser(r.loginId, r.password, orgId, r.name);
          results.push({ loginId: r.loginId, ok: true });
        } catch (e) {
          results.push({ loginId: r.loginId, ok: false, error: (e as Error).message });
        }
      }
      return json({ results });
    }

    if (action === "reset_password") {
      if (String(body.password || "").length < 6) return json({ error: "비밀번호는 6자 이상" }, 400);
      const { data: m } = await admin.from("hub_members").select("user_id").eq("login_id", body.loginId).maybeSingle();
      if (!m) return json({ error: "없는 아이디" }, 404);
      const { error } = await admin.auth.admin.updateUserById(m.user_id, { password: body.password });
      if (error) return json({ error: error.message }, 400);
      return json({ ok: true });
    }

    if (action === "delete_user") {
      const { data: m } = await admin.from("hub_members").select("user_id").eq("login_id", body.loginId).maybeSingle();
      if (!m) return json({ error: "없는 아이디" }, 404);
      if (m.user_id === u.user.id) return json({ error: "자기 계정은 삭제할 수 없습니다" }, 400);
      await admin.auth.admin.deleteUser(m.user_id);
      return json({ ok: true });
    }

    if (action === "signup_decide") {
      const { data: sg } = await admin.from("hub_signups").select("*").eq("id", body.id).maybeSingle();
      if (!sg || sg.status !== "pending") return json({ error: "이미 처리했거나 없는 신청입니다" }, 404);
      if (!body.approve) {
        await admin.auth.admin.deleteUser(sg.user_id);   // 신청 기록도 함께 지워짐
        return json({ ok: true });
      }
      let orgId = "";
      if (sg.kind === "office") {
        orgId = (me as any).org_id;
      } else {
        const { data: o } = await admin.from("hub_orgs").select("id,kind").eq("id", String(body.orgId || "")).maybeSingle();
        if (!o) return json({ error: "연결할 업체를 골라주세요" }, 400);
        if (o.kind === "office") return json({ error: "업체 가입은 솔바로 사무실에 연결할 수 없습니다" }, 400);
        orgId = o.id;
      }
      const name = String(body.name || sg.name || "").trim().slice(0, 40);
      const { error: e1 } = await admin.from("hub_members").insert({ user_id: sg.user_id, org_id: orgId, login_id: sg.login_id, name });
      if (e1) return json({ error: "승인하지 못했습니다: " + e1.message }, 400);
      const { data: who } = await admin.from("hub_members").select("login_id").eq("user_id", u.user.id).maybeSingle();
      await admin.from("hub_signups").update({ status: "approved", org_id: orgId, decided_at: new Date().toISOString(), decided_by: who?.login_id || "" }).eq("id", sg.id);
      return json({ ok: true });
    }

    return json({ error: "알 수 없는 요청" }, 400);
  } catch (e) {
    return json({ error: (e as Error).message }, 400);
  }
});
