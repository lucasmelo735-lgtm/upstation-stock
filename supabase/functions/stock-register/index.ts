// The opaque invite is the authentication credential for this endpoint.
// Only the server has the admin API key; never log request bodies or passwords.
const origin = "https://lucasmelo735-lgtm.github.io";
const headers = {"Content-Type":"application/json; charset=utf-8","Cache-Control":"no-store","Access-Control-Allow-Origin":origin,"Access-Control-Allow-Methods":"POST, OPTIONS","Access-Control-Allow-Headers":"apikey, authorization, content-type, x-client-info","Vary":"Origin"};
const reply=(data:unknown,status=200)=>new Response(JSON.stringify(data),{status,headers});
Deno.serve(async(req)=>{
  if(req.method==="OPTIONS")return new Response(null,{status:204,headers});
  if(req.method!=="POST")return reply({error:"Método inválido."},405);
  if(req.headers.get("origin")&&req.headers.get("origin")!==origin)return reply({error:"Origem inválida."},403);
  try {
    const body=await req.text();if(body.length>3000)return reply({error:"Solicitação inválida."},400);
    const {token,password,action}=JSON.parse(body);
    if(typeof token!=="string"||!/^[a-f0-9]{64}$/.test(token))return reply({error:"Convite inválido ou expirado."},400);
    const url=Deno.env.get("SUPABASE_URL"),key=Deno.env.get("SUPABASE_SERVICE_ROLE_KEY");
    if(!url||!key)return reply({error:"Configuração indisponível."},503);
    const hash=Array.from(new Uint8Array(await crypto.subtle.digest("SHA-256",new TextEncoder().encode(token)))).map(b=>b.toString(16).padStart(2,"0")).join("");
    const serverHeaders={"Content-Type":"application/json",apikey:key,Authorization:"Bearer "+key};
    const info=await fetch(url+"/rest/v1/rpc/stock_invite_info",{method:"POST",headers:serverHeaders,body:JSON.stringify({h:hash})});
    if(!info.ok)return reply({error:"Não foi possível validar o convite."},503);
    const member=await info.json();
    if(!member?.email)return reply({error:"Convite inválido, utilizado ou expirado."},400);
    if(action==="inspect")return reply({email:member.email});
    if(action!=="register"||typeof password!=="string"||password.length<10||password.length>128)return reply({error:"Escolha uma senha de 10 a 128 caracteres."},400);
    // The admin delivered the secret link to the intended person. This is not independent email verification.
    // The DB trigger atomically consumes the invite and links the new Auth UUID; concurrent attempts cannot reuse it.
    const created=await fetch(url+"/auth/v1/admin/users",{method:"POST",headers:serverHeaders,body:JSON.stringify({email:member.email,password,email_confirm:true,app_metadata:{stock_invite_hash:hash}})});
    if(!created.ok)return reply({error:"Não foi possível concluir. O convite pode ter sido usado; tente entrar ou peça ajuda ao administrador."},400);
    return reply({ok:true,email:member.email});
  } catch {return reply({error:"Não foi possível concluir o cadastro."},400)}
});
