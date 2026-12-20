-- Compare with the original backup privately. Never publish the output.
select o.part,o.ordinal,o.reason from private.message_occurrences o join private.message_jobs j using(release_id)
 where o.release_id=:'release'::uuid and j.owner_id=:'owner'::uuid and o.disposition='held' order by o.part,o.ordinal;
select encode(sha256(convert_to(string_agg(o.part||':'||o.ordinal||':'||o.reason,',' order by o.part,o.ordinal),'UTF8')),'hex')
from private.message_occurrences o join private.message_jobs j using(release_id)
 where o.release_id=:'release'::uuid and j.owner_id=:'owner'::uuid and o.disposition='held';
