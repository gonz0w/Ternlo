CREATE INDEX readings_window ON public.readings (tenant_id, sensor_id, sequence DESC) INCLUDE (tenths);
