do $do$
declare r record;
begin
 for r in
   select p.id,(array_agg(l.entry_group_id))[1] as gid
   from purchases p join ledger l on l.company_id=p.company_id and l.ref_id=p.id
   where p.is_received and p.ledger_entry_group_id is null
   group by p.id,p.grand_total,p.amount_paid
   having count(distinct l.entry_group_id)=1
      and abs(p.grand_total-coalesce((select sum(pi.qty*pi.unit_price) from purchase_items pi where pi.purchase_id=p.id),0))<=.05
      and abs(sum(l.debit)-sum(l.credit))<=.01
      and count(*) filter (where l.account_code='1200' and abs(l.debit-p.grand_total)<=.01)=1
      and (
        (coalesce(p.amount_paid,0)<=.01 and count(*) filter (where l.account_code='2100' and abs(l.credit-p.grand_total)<=.01)=1)
        or
        (abs(coalesce(p.amount_paid,0)-p.grand_total)<=.01 and count(*) filter (where l.account_code='1001' and abs(l.credit-p.grand_total)<=.01)=1)
        or
        (coalesce(p.amount_paid,0)>.01 and p.amount_paid<p.grand_total and count(*) filter (where l.account_code='2100' and abs(l.credit-(p.grand_total-p.amount_paid))<=.01)=1 and count(*) filter (where l.account_code='1001' and abs(l.credit-p.amount_paid)<=.01)=1)
      )
 loop
   update purchases set ledger_entry_group_id=r.gid where id=r.id and ledger_entry_group_id is null;
 end loop;
end $do$;