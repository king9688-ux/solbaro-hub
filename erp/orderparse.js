// 발주서 엑셀 읽기 (ERP 화면과 같은 읽는 법). 소통센터 주문하기에서 파일을 올릴 때만 불러온다.
window.ERPParse=(()=>{
const $=s=>document.querySelector(s),$$=s=>[...document.querySelectorAll(s)];
const esc=s=>String(s??'').replace(/[&<>"]/g,c=>({'&':'&amp;','<':'&lt;','>':'&gt;','"':'&quot;'}[c]));
const won=n=>n==null||isNaN(n)?'':Math.round(n).toLocaleString('ko-KR');
const num=n=>n==null||n===''?'':(+n).toLocaleString('ko-KR',{maximumFractionDigits:2});
const b2u=s=>{const u=new Uint8Array(s.length);for(let i=0;i<s.length;i++)u[i]=s.charCodeAt(i)&255;return u};
const u2b=u=>{let s='';for(let i=0;i<u.length;i+=8192)s+=String.fromCharCode.apply(null,u.subarray(i,i+8192));return s};
const dec=(u,cs)=>{try{return new TextDecoder((cs||'utf-8').toLowerCase().replace('ks_c_5601-1987','euc-kr')).decode(u)}catch{return new TextDecoder().decode(u)}};

/* ---------- 메일(.eml) 읽기 ---------- */
function qp(s){return s.replace(/=\r?\n/g,'').replace(/=([0-9A-F]{2})/gi,(m,h)=>String.fromCharCode(parseInt(h,16)))}
/* 제목·이름의 =?utf-8?B?..?= 풀기. 한 글자가 두 조각에 걸쳐 잘린 경우가 있어 조각을 이어 붙인 뒤 한꺼번에 푼다 */
function words(v){if(!v)return'';v=v.replace(/\?=\s+=\?/g,'?==?');let out='',buf='',cs='';
  const flush=()=>{if(buf){out+=dec(b2u(buf),cs);buf=''}};
  const re=/=\?([^?]+)\?([BbQq])\?([^?]*)\?=/g;let last=0,m;
  while((m=re.exec(v))){if(m.index>last){flush();out+=v.slice(last,m.index)}
    if(cs&&cs!==m[1].toLowerCase())flush();cs=m[1].toLowerCase();
    try{buf+=m[2].toUpperCase()==='B'?atob(m[3]):qp(m[3].replace(/_/g,' '))}catch{}
    last=re.lastIndex}
  flush();return out+v.slice(last)}
function heads(raw){const h={};raw.replace(/\r?\n[ \t]+/g,' ').split(/\r?\n/).forEach(l=>{const i=l.indexOf(':');if(i>0){const k=l.slice(0,i).toLowerCase();if(!(k in h))h[k]=l.slice(i+1).trim()}});return h}
const param=(v,k)=>{const m=new RegExp(k+'\\*?=(?:"([^"]*)"|([^;\\s]*))','i').exec(v||'');return m?(m[1]??m[2]):''};
function part(raw,out){const cut=/\r?\n\r?\n/.exec(raw);if(!cut)return;const h=heads(raw.slice(0,cut.index)),body=raw.slice(cut.index+cut[0].length);
  const ct=h['content-type']||'text/plain',type=ct.split(';')[0].trim().toLowerCase();
  if(type.startsWith('multipart/')){const b=param(ct,'boundary');if(!b)return;
    body.split('--'+b).slice(1).forEach(p=>{if(!p.startsWith('--'))part(p.replace(/^\r?\n/,''),out)});return}
  const enc=(h['content-transfer-encoding']||'').toLowerCase();let bin=body;
  if(enc==='base64'){try{bin=atob(body.replace(/[^A-Za-z0-9+/=]/g,''))}catch{bin=''}}else if(enc==='quoted-printable')bin=qp(body);
  let name=words(param(h['content-disposition'],'filename')||param(ct,'name'));
  if(/^utf-8''/i.test(name)){try{name=decodeURIComponent(name.slice(7))}catch{}}
  if(name)out.atts.push({name,bytes:b2u(bin)});
  else if(type==='text/html')out.html+=dec(b2u(bin),param(ct,'charset'));
  else if(type==='text/plain')out.text+=dec(b2u(bin),param(ct,'charset'))}
function readEml(u8){const raw=u2b(u8),cut=/\r?\n\r?\n/.exec(raw),h=heads(raw.slice(0,cut?cut.index:0));
  const o={atts:[],html:'',text:''};part(raw,o);
  const from=words(h.from||''),nm=(/^\s*"?([^"<]*)"?\s*</.exec(from)||[])[1]||from;
  o.from=nm.trim().replace(/\(\d+\)$/,'');o.subject=words(h.subject||'');
  const d=new Date(h['x-google-original-date']||h.date||'');o.date=isNaN(d)?null:d;
  o.imgs=[...o.html.matchAll(/src="(data:image\/[^"]+)"/g)].map(m=>m[1]);
  o.bodyText=(o.text||o.html.replace(/<style[\s\S]*?<\/style>/gi,' ').replace(/<[^>]+>/g,' ')).replace(/&nbsp;/g,' ').replace(/https?:\/\/\S+/g,'').replace(/\s+/g,' ').trim();
  return o}

/* ---------- 엑셀 읽기: 머리글 이름으로 양식을 알아낸다 ---------- */
const clean=v=>String(v??'').replace(/\s+/g,' ').trim();
const key=v=>String(v??'').replace(/\s+/g,'');
function ymd(v){if(v==null||v==='')return'';
  if(v instanceof Date)return v.toISOString().slice(0,10);
  if(typeof v==='number'&&v>20000&&v<80000)return new Date(Math.round((v-25569)*86400000)).toISOString().slice(0,10);
  const m=/(\d{4})[-./](\d{1,2})[-./](\d{1,2})/.exec(String(v));return m?m[1]+'-'+m[2].padStart(2,'0')+'-'+m[3].padStart(2,'0'):clean(v)}
const toN=v=>{if(v===''||v==null)return null;const n=typeof v==='number'?v:parseFloat(String(v).replace(/,/g,''));return isNaN(n)?null:n};
function readBook(u8,fname,mail){
  if(!window.XLSX)return{err:'엑셀 읽는 도구를 불러오지 못했습니다 (인터넷 연결 확인)'};
  let names;try{names=XLSX.read(u8,{type:'array',bookSheets:true}).SheetNames}catch(e){return{err:'엑셀을 열지 못했습니다: '+e.message}}
  const led=names.includes('발주원장');
  let wb;try{wb=XLSX.read(u8,{type:'array',sheets:led?['발주원장']:undefined})}catch(e){return{err:'엑셀을 열지 못했습니다: '+e.message}}
  const rows=XLSX.utils.sheet_to_json(wb.Sheets[led?'발주원장':wb.SheetNames[0]],{header:1,raw:true,defval:''});
  let hi=-1;for(let i=0;i<Math.min(rows.length,12);i++){const k=rows[i].map(key);if(k.includes('품명')||k.includes('상품명')||k.includes('제품명')||k.includes('식품명')||(k.includes('품목')&&k.includes('수량'))){hi=i;break}}
  if(hi<0)return{err:'머리글(품명·수량 등)을 찾지 못한 양식입니다'};
  /* 같은 프로그램이라도 머리글 이름이 조금씩 다르다: 식품명=상품명, 당초일자=당초납품일, 업체가=단가 */
  const H0=rows[hi].map(key),AL={당초일자:'당초납품일',변경일자:'변경납품일',업체가:'단가'};if(!H0.some(x=>x==='품명'||x==='상품명'||x==='제품명'))AL.식품명='상품명';
  const H=H0.map(x=>AL[x]||x),col=(...n)=>{for(const x of n){const i=H.indexOf(x);if(i>=0)return i}return -1},body=rows.slice(hi+1);
  const g=(r,i)=>i<0?'':r[i];
  const subjAg=clean((/\]\s*(.+?)\s*발주서/.exec(mail?.subject||'')||[])[1]||mail?.from||'');
  if(led){ /* 제조원이 보낸 월 마감 원장 */
    const c={d:col('납기일'),to:col('납품처'),sc:col('학교명'),it:col('제품명'),q:col('수량kg','수량'),p:col('단가'),a:col('금액')};
    const top=rows.slice(0,hi).flat().map(clean),tk=top.map(key),ti=tk.findIndex(x=>x==='금액'),qi=tk.findIndex(x=>x.startsWith('총수량'));
    const dc=+((/(\d+(?:\.\d+)?)%\s*dc/i.exec(rows[hi].map(clean).join(' '))||[])[1]||0);
    const lines=body.filter(r=>clean(g(r,c.it))&&toN(g(r,c.q))).map(r=>({due:ymd(g(r,c.d)),to:clean(g(r,c.to)).replace(/^[`★*\s]+/,''),school:clean(g(r,c.sc)),item:clean(g(r,c.it)),qty:toN(g(r,c.q)),price:toN(g(r,c.p)),amt:toN(g(r,c.a))}));
    const sup=clean((top.filter(x=>/^상\s*호\s*:/.test(x))[1]||'').replace(/^상\s*호\s*:/,''));
    return{kind:'ledger',fmt:'제조원 월 마감 원장',lines,statedAmt:ti>=0?toN(top[ti+1]):null,statedQty:qi>=0?toN(top[qi+1]):null,supplier:sup||mail?.from||'',title:clean(rows[0][0]),dc}}
  if(H.includes('품목')&&H.includes('월')&&H.includes('일')){ /* 손으로 만든 주문서: 월·일이 따로 있고 연도가 없다. 주문서에 적힌 날짜(없으면 메일 받은 날)를 기준으로 연도를 붙인다 */
    const isoRe=/^\d{4}-\d\d-\d\d$/,base=rows.slice(0,hi).flat().map(ymd).find(x=>isoRe.test(x))||(mail?.date?mail.date.toISOString().slice(0,10):new Date().toISOString().slice(0,10));
    const c={mo:col('월'),dd:col('일'),it:col('품목'),u:col('단량','단위'),q:col('수량'),sc:col('발주처','납품처','학교명','학교'),m:col('비고')};
    const due=r=>{const mo=toN(g(r,c.mo)),dd=toN(g(r,c.dd));if(!mo||!dd)return'';let y=+base.slice(0,4);if(+base.slice(5,7)-mo>=6)y++;return y+'-'+String(mo).padStart(2,'0')+'-'+String(dd).padStart(2,'0')};
    const lines=body.filter(r=>clean(g(r,c.it))&&toN(g(r,c.q))!=null).map(r=>({agency:subjAg,due:due(r),school:clean(g(r,c.sc)),item:clean(g(r,c.it)),spec:'',qty:toN(g(r,c.q)),unit:clean(g(r,c.u)),price:null,maker:'',contract:'',memo:clean(g(r,c.m))}));
    return{kind:'order',fmt:'엑셀 주문서',title:clean(rows[0][0]),lines}}
  if(H.includes('당초납품일')){ /* 두탑ERP 수정발주서 */
    const t=clean(rows[0][0]),ag=clean((/^(.+?)\(\d{3}-\d{2}-\d{5}\)/.exec(t)||[])[1]||'')||subjAg;
    const c={d0:col('당초납품일'),d1:col('변경납품일'),it:col('상품명'),sp:col('식품설명'),sz:col('규격'),u:col('단위'),q0:col('변경전수량'),q1:col('변경후수량'),sc:col('납품처','학교명','학교'),st:col('상태'),m:col('비고'),p:col('단가')};
    const lines=body.filter(r=>clean(g(r,c.it))).map(r=>({agency:ag,due:ymd(g(r,c.d1)),due0:ymd(g(r,c.d0)),school:clean(g(r,c.sc)),item:clean(g(r,c.it)),spec:[clean(g(r,c.sp)),clean(g(r,c.sz))].filter(Boolean).join(' · '),qty:toN(g(r,c.q1)),qty0:toN(g(r,c.q0)),unit:clean(g(r,c.u)),price:toN(g(r,c.p)),maker:'',contract:'',memo:clean(g(r,c.m)),chg:clean(g(r,c.st))||'변경'}));
    return{kind:'change',fmt:'두탑ERP 수정발주서',title:t,lines}}
  if(H.includes('상품명')&&H.includes('일자')){ /* 두탑ERP 발주서 */
    const t=clean(rows[0][0]),ag=clean((/^(.+?)\(\d{3}-\d{2}-\d{5}\)/.exec(t)||[])[1]||'')||subjAg;
    const c={d:col('일자'),it:col('상품명'),sp:col('식품설명'),sz:col('규격'),q:col('수량'),u:col('단위'),sc:col('납품처','학교명','학교'),m:col('비고'),p:col('단가')};
    const lines=body.filter(r=>clean(g(r,c.it))&&toN(g(r,c.q))!=null).map(r=>({agency:ag,due:ymd(g(r,c.d)),school:clean(g(r,c.sc)),item:clean(g(r,c.it)),spec:[clean(g(r,c.sp)),clean(g(r,c.sz))].filter(Boolean).join(' · '),qty:toN(g(r,c.q)),unit:clean(g(r,c.u)),price:toN(g(r,c.p)),maker:'',contract:'',memo:clean(g(r,c.m))}));
    return{kind:'order',fmt:H.includes('식품설명')?'두탑ERP 발주서':'엑셀 주문서',title:t,lines}}
  if(H.includes('품명')&&H.includes('납기일')){ /* 급식 발주 프로그램 엑셀 (자세한 양식 / 줄인 양식 모두) */
    const c={d:col('납기일'),it:col('품명'),sp:col('규격'),q:col('수량'),u:col('단위'),sc:col('학교'),p:col('단가'),mk:col('제조원'),ct:col('계약명'),m:col('비고'),m2:col('납품메모'),by:col('발주자'),or:col('원산지')};
    const lines=body.filter(r=>clean(g(r,c.it))).map(r=>({agency:clean(g(r,c.by))||subjAg,due:ymd(g(r,c.d)),school:clean(g(r,c.sc)),item:clean(g(r,c.it)),spec:clean(g(r,c.sp)),qty:toN(g(r,c.q)),unit:clean(g(r,c.u)),price:toN(g(r,c.p)),maker:clean(g(r,c.mk)),contract:clean(g(r,c.ct)),origin:clean(g(r,c.or)),memo:[clean(g(r,c.m)),clean(g(r,c.m2))].filter(Boolean).join(' / ')}));
    return{kind:'order',fmt:'급식 발주 프로그램 엑셀'+(H.length>20?' (자세한 양식)':' (줄인 양식)'),lines}}
  return{err:'처음 보는 양식입니다 (머리글: '+H.filter(Boolean).slice(0,6).join(', ')+'…)'}}


return {readBook};
})();
