-- Private review. Bind release and owner through psql on the operator connection.
select jsonb_build_object('release',j.release_id,'plan',j.plan,'committed',
 (select coalesce(jsonb_agg(b.payload_digest order by b.batch),'[]') from private.message_batches b
  where b.release_id=j.release_id and b.stored_digest=private.message_batch_digest(b.release_id,b.batch)))
from private.message_jobs j where j.release_id=:'release'::uuid and j.owner_id=:'owner'::uuid;
