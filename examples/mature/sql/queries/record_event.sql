INSERT INTO public.events (tenant_id, sensor_id, sequence, alert, label)
VALUES ($1, $2, $3, $4, $5)
ON CONFLICT (tenant_id, sensor_id, sequence) DO NOTHING RETURNING sequence
