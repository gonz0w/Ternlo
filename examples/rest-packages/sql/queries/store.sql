INSERT INTO public.readings (tenant_id, sensor_id, sequence, tenths)
VALUES ($1, $2, $3, $4)
ON CONFLICT (tenant_id, sensor_id, sequence) DO NOTHING RETURNING sequence
