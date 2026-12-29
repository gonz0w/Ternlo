-- Expand first. Existing and untagged writers remain v1.
ALTER TABLE events ADD COLUMN format smallint NOT NULL DEFAULT 1 CHECK(format IN (1,2));
ALTER TABLE events ALTER COLUMN format SET DEFAULT
    coalesce(nullif(current_setting('warehouse.revision',true),''),'1')::smallint;
