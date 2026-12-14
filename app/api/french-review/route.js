import { createClient } from '@supabase/supabase-js';
import { MODEL, MAX_TEXT, SYSTEM, SCHEMA, makeInput, validateReview, segment } from '../../../lib/french-review.mjs';
export const runtime='nodejs';
export const dynamic='force-dynamic';
export const maxDuration=60;
const headers={'Cache-Control':'no-store','X-Content-Type-Options':'nosniff'};
const reply=(data,status=200)=>Response.json(data,{status,headers});
// Preview-only, signed-in access. In-memory throttling is best effort; a durable quota is required before public launch.
const buckets=new Map();let windowStart=Date.now(),globalCount=0;
function throttle(id){
 const now=Date.now();if(now-windowStart>3600000){windowStart=now;globalCount=0;buckets.clear();}
 const b=buckets.get(id)||{count:0,last:0};
 if(globalCount>=40||b.count>=8||now-b.last<15000)return false;
 b.count++;b.last=now;buckets.set(id,b);globalCount++;return true;
}
export async function POST(request){
 if(process.env.VERCEL_ENV!=='preview'&&process.env.ARPREE_CONTEXT_REVIEW_ENABLED!=='true')return reply({error:'disabled'},503);
 const origin=request.headers.get('origin');if(origin&&origin!==new URL(request.url).origin)return reply({error:'forbidden'},403);
 const auth=request.headers.get('authorization')||'';
 if(!auth.startsWith('Bearer ')||auth.length>8192)return reply({error:'sign_in'},401);
 const token=auth.slice(7);
 const client=createClient('https://yqkecyadcnvgdxzlaidx.supabase.co','sb_publishable_Yq2LxHlIKa5mvXMi1Fuy-A_xOsCAm-q',{auth:{persistSession:false,autoRefreshToken:false}});
 let user;
 try{const result=await client.auth.getUser(token);if(result.error||!result.data.user)return reply({error:'sign_in'},401);user=result.data.user;}catch{return reply({error:'sign_in'},401);}
 let input;
 try{if(Number(request.headers.get('content-length'))>24000)return reply({error:'too_long'},413);const raw=await request.text();if(raw.length>24000)return reply({error:'too_long'},413);input=JSON.parse(raw);}catch{return reply({error:'invalid'},400);}
 if(typeof input?.text!=='string'||!input.text.trim()||input.text.length>MAX_TEXT||segment(input.text).length>60)return reply({error:'too_long'},400);
 if(input.consent!==true)return reply({error:'consent'},400);
 const key=process.env.AI_GATEWAY_API_KEY||process.env.VERCEL_OIDC_TOKEN;
 if(!key)return reply({error:'unavailable'},503);
 if(!throttle(user.id))return reply({error:'rate_limit'},429);
 try{
  const res=await fetch('https://ai-gateway.vercel.sh/v1/chat/completions',{method:'POST',headers:{Authorization:'Bearer '+key,'Content-Type':'application/json'},cache:'no-store',signal:AbortSignal.timeout(48000),body:JSON.stringify({
   model:MODEL,messages:[{role:'system',content:SYSTEM},{role:'user',content:makeInput(input.text,input.language,input.level)}],
   max_completion_tokens:6500,reasoning_effort:'low',response_format:{type:'json_schema',json_schema:{name:'french_journal_review',strict:true,schema:SCHEMA}}
  })});
  if(!res.ok)return reply({error:res.status===429?'rate_limit':'unavailable'},503);
  const result=await res.json(),choice=result.choices?.[0];
  if(choice?.finish_reason!=='stop'||typeof choice.message?.content!=='string')return reply({error:'incomplete'},502);
  return reply(validateReview(JSON.parse(choice.message.content),input.text));
 }catch{return reply({error:'unavailable'},503);}
}
