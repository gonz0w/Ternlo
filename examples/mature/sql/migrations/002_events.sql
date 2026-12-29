CREATE TABLE public.events(
    tenant_id bigint NOT NULL,
    sensor_id bigint NOT NULL,
    sequence bigint NOT NULL,
    alert boolean NOT NULL,
    label text,
    PRIMARY KEY(tenant_id,sensor_id,sequence),
    FOREIGN KEY(tenant_id,sensor_id,sequence) REFERENCES public.readings
);
GRANT SELECT,INSERT ON public.events TO ternlo_app;
