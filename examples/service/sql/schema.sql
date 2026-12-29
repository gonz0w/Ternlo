CREATE TABLE public.readings (
    tenant_id bigint NOT NULL,
    sensor_id bigint NOT NULL,
    sequence bigint NOT NULL CHECK (sequence BETWEEN 0 AND 4294967295),
    tenths smallint NOT NULL,
    PRIMARY KEY (tenant_id, sensor_id, sequence)
);
REVOKE ALL ON public.readings FROM PUBLIC;
GRANT SELECT, INSERT ON public.readings TO ternlo_app;
