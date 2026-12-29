SELECT sequence, alert, label FROM public.events
WHERE tenant_id = $1 AND sensor_id = $2 ORDER BY sequence DESC LIMIT 50
