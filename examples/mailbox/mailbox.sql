-- Install once in a dedicated database. Only the trusted host uses this role.
CREATE TABLE mailbox_delivery (
    mailbox bigint NOT NULL CHECK (mailbox > 0),
    id bigint NOT NULL CHECK (id > 0),
    payload text NOT NULL CHECK (octet_length(payload) BETWEEN 1 AND 4096),
    due_ms bigint NOT NULL CHECK (due_ms >= 0 AND due_ms < 9223372036854775807),
    ready_ms bigint NOT NULL CHECK (ready_ms >= due_ms),
    attempt bigint NOT NULL DEFAULT 0,
    phase text NOT NULL DEFAULT 'pending',
    PRIMARY KEY (mailbox, id),
    CHECK ((phase IN ('pending','cancelled') AND attempt = 0 AND ready_ms = due_ms)
        OR (phase IN ('leased','acknowledged') AND attempt > 0 AND ready_ms > due_ms))
);

CREATE INDEX mailbox_due ON mailbox_delivery (mailbox, ready_ms, id)
    WHERE phase IN ('pending','leased');

GRANT SELECT, INSERT (mailbox, id, payload, due_ms, ready_ms),
    UPDATE (phase, attempt, ready_ms) ON mailbox_delivery TO ternlo_app;
