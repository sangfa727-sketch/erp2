
revoke all on function public.rpc_post_pos_sale_from_draft_v2(uuid,text,jsonb) from public;
revoke all on function public.rpc_record_ar_payment_v2(uuid,numeric,text,uuid,uuid,date,text) from public;
revoke all on function public.rpc_record_ap_payment_v2(uuid,numeric,text,uuid,uuid,date,text) from public;
revoke all on function public.rpc_record_expense_v2(date,text,text,numeric,text,uuid,text,uuid) from public;
revoke all on function public.rpc_record_sales_return_v2(uuid,uuid,jsonb,numeric,text,uuid,text) from public;

grant execute on function public.rpc_post_pos_sale_from_draft_v2(uuid,text,jsonb) to authenticated;
grant execute on function public.rpc_record_ar_payment_v2(uuid,numeric,text,uuid,uuid,date,text) to authenticated;
grant execute on function public.rpc_record_ap_payment_v2(uuid,numeric,text,uuid,uuid,date,text) to authenticated;
grant execute on function public.rpc_record_expense_v2(date,text,text,numeric,text,uuid,text,uuid) to authenticated;
grant execute on function public.rpc_record_sales_return_v2(uuid,uuid,jsonb,numeric,text,uuid,text) to authenticated;
