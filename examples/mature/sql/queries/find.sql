SELECT sequence, tenths FROM public.readings
WHERE tenant_id = $1 AND sensor_id = $2 AND sequence = $3 LIMIT 1
