import { createClient } from 'npm:@supabase/supabase-js@2.120.0'
const BUCKET='discrepancy-evidence'
const MAX_BYTES=10*1024*1024
const MIME_BY_EXT:Record<string,string>={pdf:'application/pdf',jpg:'image/jpeg',jpeg:'image/jpeg',png:'image/png'}
const CORS={'Access-Control-Allow-Origin':'*','Access-Control-Allow-Headers':'authorization, x-client-info, apikey, content-type','Access-Control-Allow-Methods':'POST, OPTIONS'}
const json=(status:number,body:Record<string,unknown>)=>new Response(JSON.stringify(body),{status,headers:{...CORS,'Content-Type':'application/json','Cache-Control':'no-store'}})
const isUuid=(v:unknown):v is string=>typeof v==='string'&&/^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i.test(v)
function detectMime(b:Uint8Array):string|null{
 if(b.length>=5&&new TextDecoder().decode(b.slice(0,5))==='%PDF-')return'application/pdf'
 if(b.length>=8&&[137,80,78,71,13,10,26,10].every((v,i)=>b[i]===v))return'image/png'
 if(b.length>=3&&b[0]===255&&b[1]===216&&b[2]===255)return'image/jpeg'
 return null
}
Deno.serve(async(req:Request)=>{
 if(req.method==='OPTIONS')return new Response('ok',{headers:CORS})
 if(req.method!=='POST')return json(405,{error:'Method not allowed'})
 const authorization=req.headers.get('Authorization')
 if(!authorization?.startsWith('Bearer '))return json(401,{error:'Authentication required'})
 try{
  const body=await req.json()
  const {caseId,objectPath,caption,fileName}=body
  if(!isUuid(caseId)||typeof objectPath!=='string'||typeof caption!=='string'||!caption.trim()||caption.trim().length>1000
   ||typeof fileName!=='string'||!fileName.trim()||fileName.length>180||/[\\/]/.test(fileName))return json(400,{error:'Invalid evidence details'})
  const parts=objectPath.split('/')
  const fileParts=(parts[2]||'').split('.')
  const ext=fileParts.length===2?fileParts[1].toLowerCase():''
  if(parts.length!==3||!isUuid(parts[0])||parts[1]!==caseId||!isUuid(fileParts[0])||!MIME_BY_EXT[ext])return json(400,{error:'Invalid evidence object path'})
  const url=Deno.env.get('SUPABASE_URL')
  const anonKey=Deno.env.get('SUPABASE_ANON_KEY')||Deno.env.get('SUPABASE_PUBLISHABLE_KEY')
  const serviceKey=Deno.env.get('SUPABASE_SERVICE_ROLE_KEY')
  if(!url||!anonKey||!serviceKey)return json(500,{error:'Evidence service is not configured'})
  const userClient=createClient(url,anonKey,{global:{headers:{Authorization:authorization}},auth:{persistSession:false,autoRefreshToken:false}})
  const {data:authData,error:authError}=await userClient.auth.getUser()
  if(authError||!authData.user)return json(401,{error:'Invalid session'})
  // This read is RLS-gated by active tenant and Money Flow permission.
  const {data:caseRow,error:caseError}=await userClient.from('discrepancy_cases').select('id,company_id').eq('id',caseId).maybeSingle()
  if(caseError||!caseRow||parts[0]!==caseRow.company_id)return json(403,{error:'Case is unavailable for this account'})
  // Download with caller JWT so Storage RLS independently rechecks tenant and permission.
  const {data:blob,error:downloadError}=await userClient.storage.from(BUCKET).download(objectPath)
  if(downloadError||!blob)return json(403,{error:'Uploaded evidence is not accessible'})
  if(blob.size<1||blob.size>MAX_BYTES)return json(413,{error:'Evidence exceeds the 10 MB limit'})
  const bytes=new Uint8Array(await blob.arrayBuffer())
  const detectedMime=detectMime(bytes)
  if(!detectedMime||detectedMime!==MIME_BY_EXT[ext])return json(415,{error:'File content does not match an allowed PDF, JPG or PNG type'})
  const digest=await crypto.subtle.digest('SHA-256',bytes)
  const sha256=Array.from(new Uint8Array(digest)).map(v=>v.toString(16).padStart(2,'0')).join('')
  // Only this trusted function uses the service key; the browser cannot call the finalizer RPC.
  const adminClient=createClient(url,serviceKey,{auth:{persistSession:false,autoRefreshToken:false}})
  const {data:evidenceId,error:finalizeError}=await adminClient.rpc('rpc_finalize_discrepancy_evidence',{
   p_company_id:caseRow.company_id,p_case_id:caseRow.id,p_added_by:authData.user.id,
   p_storage_uri:`storage://${BUCKET}/${objectPath}`,p_content_sha256:sha256,p_caption:caption.trim(),
   p_evidence_type:detectedMime.startsWith('image/')?'image':'document',
   p_file_name:fileName.trim(),p_mime_type:detectedMime,p_file_size_bytes:bytes.byteLength,
  })
  if(finalizeError||!evidenceId)return json(409,{error:'Evidence could not be finalized'})
  return json(200,{evidenceId,sha256,mimeType:detectedMime,size:bytes.byteLength})
 }catch{return json(400,{error:'Invalid evidence request'})}
})
