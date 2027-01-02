// REST client with no third-party dependencies. Only the public key is distributed.
const API=(()=>{
 const cfg=globalThis.STOCK_CONFIG, storageKey='upstation.stock.v4.session';
 let session=null,refreshing=null;
 try{session=JSON.parse(localStorage.getItem(storageKey)||'null')}catch{}
 const save=s=>{session=s?.access_token&&s?.refresh_token?s:null;try{session?localStorage.setItem(storageKey,JSON.stringify(session)):localStorage.removeItem(storageKey)}catch{}};
 class RequestError extends Error{constructor(message,status){super(message);this.status=status}}
 async function request(path,method='GET',body,token=null){
  const headers={apikey:cfg.key,'Content-Type':'application/json'};if(token)headers.Authorization='Bearer '+token;
  let response;try{response=await fetch(cfg.url+path,{method,headers,body:body===undefined?undefined:JSON.stringify(body),cache:'no-store'})}catch{throw new RequestError('Falha de conexão. Confira a internet e tente novamente.',0)}
  let data;try{data=await response.json()}catch{data=null}
  if(!response.ok)throw new RequestError(data?.error_description||data?.message||data?.msg||data?.error||'Solicitação não concluída.',response.status);
  return data;
 }
 async function login(email,password){const x=await request('/auth/v1/token?grant_type=password','POST',{email,password});save({...x,expires_at:Math.floor(Date.now()/1000)+x.expires_in});return x}
 async function refresh(force=false){
  if(!session)throw new RequestError('Entre novamente.',401);
  if(!force&&session.expires_at>Date.now()/1000+45)return session;
  if(!refreshing)refreshing=(async()=>{try{let x=await request('/auth/v1/token?grant_type=refresh_token','POST',{refresh_token:session.refresh_token});save({...x,expires_at:Math.floor(Date.now()/1000)+x.expires_in});return session}catch(e){if(e.status===400||e.status===401)save(null);throw e}finally{refreshing=null}})();
  return refreshing;
 }
 async function rpc(a){let s=await refresh();try{return await request('/rest/v1/rpc/stock_api','POST',{a},s.access_token)}catch(e){if(e.status!==401)throw e;s=await refresh(true);return request('/rest/v1/rpc/stock_api','POST',{a},s.access_token)}}
 async function logout(){let prev=session;save(null);if(prev)try{await request('/auth/v1/logout?scope=local','POST',{},prev.access_token)}catch{}}
 async function changedPassword(password){let s=await refresh();return request('/auth/v1/user','PUT',{password},s.access_token)}
 async function invite(token,action,password){return request('/functions/v1/stock-register','POST',{token,action,password})}
 return {login,rpc,logout,refresh,invite,changedPassword,hasSession:()=>!!session,sessionId:()=>session?.user?.id||'',clear:()=>save(null),RequestError};
})();
