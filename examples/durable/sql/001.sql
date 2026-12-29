-- Installed in a new run-specific schema. All service calls run as ternlo_app.
CREATE TABLE nodes(id bigint PRIMARY KEY CHECK(id BETWEEN 1 AND 3), seen timestamptz NOT NULL);
CREATE TABLE streams(id bigint PRIMARY KEY, version bigint NOT NULL DEFAULT 0);
INSERT INTO streams(id) VALUES (1),(2),(3);
CREATE TABLE commands(
    key bigint PRIMARY KEY CHECK(key > 0),
    src bigint NOT NULL REFERENCES streams,
    dst bigint NOT NULL CHECK(dst BETWEEN 0 AND 3 AND dst <> src),
    units bigint NOT NULL CHECK(units BETWEEN 1 AND 10000),
    phase text NOT NULL DEFAULT 'debit' CHECK(phase IN ('debit','credit','refund','done','rejected','compensated')),
    result bigint NOT NULL DEFAULT -1,
    worker bigint NOT NULL DEFAULT 0,
    queued timestamptz NOT NULL DEFAULT clock_timestamp()
);
CREATE TABLE events(
    depot bigint NOT NULL REFERENCES streams,
    seq bigint NOT NULL,
    key bigint NOT NULL REFERENCES commands,
    phase text NOT NULL,
    delta bigint NOT NULL,
    hold_delta bigint NOT NULL,
    worker bigint NOT NULL,
    PRIMARY KEY(depot,seq), UNIQUE(key,phase)
);
CREATE TABLE snapshots(depot bigint PRIMARY KEY REFERENCES streams, seq bigint NOT NULL,
    available bigint NOT NULL, held bigint NOT NULL);
INSERT INTO snapshots SELECT id,0,100,0 FROM streams;
CREATE TABLE outbox(key bigint PRIMARY KEY REFERENCES commands, outcome text NOT NULL, delivered boolean NOT NULL DEFAULT false);
CREATE TABLE receipts(key bigint PRIMARY KEY REFERENCES commands, outcome text NOT NULL, consumer bigint NOT NULL);

CREATE VIEW recovered AS
 SELECT s.depot,s.seq AS checkpoint,
    (s.available+coalesce(sum(e.delta),0))::bigint AS available,
    (s.held+coalesce(sum(e.hold_delta),0))::bigint AS held,
    count(e.seq) AS tail
 FROM snapshots s LEFT JOIN events e ON e.depot=s.depot AND e.seq>s.seq
 GROUP BY s.depot;

CREATE FUNCTION owner_for(d bigint) RETURNS bigint LANGUAGE sql VOLATILE SET search_path FROM CURRENT AS $$
 SELECT id FROM nodes WHERE seen > clock_timestamp()-interval '3 seconds'
 ORDER BY (id-d+3)%3 LIMIT 1
$$;

CREATE FUNCTION submit(n bigint,k bigint,a bigint,b bigint,u bigint) RETURNS text LANGUAGE plpgsql SET search_path FROM CURRENT AS $$
DECLARE c commands;
BEGIN
 INSERT INTO commands(key,src,dst,units) VALUES(k,a,b,u) ON CONFLICT DO NOTHING;
 SELECT * INTO STRICT c FROM commands WHERE key=k;
 IF (c.src,c.dst,c.units) IS DISTINCT FROM (a,b,u) THEN RETURN 'conflict'; END IF;
 RETURN c.phase;
END $$;

-- The caller holds the command and stream locks until it commits or disconnects.
CREATE FUNCTION claim(n bigint) RETURNS TABLE(k bigint,d bigint,v bigint,stock bigint,held bigint,change bigint)
LANGUAGE plpgsql SET search_path FROM CURRENT AS $$
DECLARE c commands; r recovered;
BEGIN
 SELECT * INTO c FROM commands
 WHERE phase IN ('debit','credit','refund') AND owner_for(CASE WHEN phase='credit' THEN dst ELSE src END)=n
 ORDER BY queued,key LIMIT 1 FOR UPDATE SKIP LOCKED;
 IF NOT FOUND THEN RETURN; END IF;
 PERFORM id FROM streams WHERE id IN (c.src,c.dst) ORDER BY id FOR UPDATE;
 k:=c.key;
 d:=CASE WHEN c.phase='credit' THEN c.dst ELSE c.src END;
 SELECT version INTO STRICT v FROM streams WHERE id=d;
 SELECT * INTO STRICT r FROM recovered WHERE depot=d;
 IF r.checkpoint+r.tail<>v THEN RAISE EXCEPTION 'incomplete stream'; END IF;
 stock:=r.available;
 held:=r.held-CASE WHEN c.phase='refund' THEN c.units ELSE 0 END;
 change:=CASE WHEN c.phase='debit' THEN -c.units ELSE c.units END;
 RETURN NEXT;
END $$;

CREATE FUNCTION append_event(n bigint,d bigint,k bigint,p text,x bigint,h bigint)
RETURNS void LANGUAGE plpgsql SET search_path FROM CURRENT AS $$
DECLARE v bigint; r recovered;
BEGIN
 UPDATE streams SET version=version+1 WHERE id=d RETURNING version INTO STRICT v;
 INSERT INTO events(depot,seq,key,phase,delta,hold_delta,worker) VALUES(d,v,k,p,x,h,n);
 SELECT * INTO STRICT r FROM recovered WHERE depot=d;
 IF r.available<0 OR r.held<0 OR r.available+r.held>120 THEN RAISE EXCEPTION 'invalid stock'; END IF;
 IF v%3=0 THEN
   UPDATE snapshots SET seq=v,available=r.available,held=r.held WHERE depot=d;
 END IF;
END $$;

CREATE FUNCTION finish(n bigint,k bigint,v bigint,accepted boolean,balance bigint)
RETURNS text LANGUAGE plpgsql SET search_path FROM CURRENT AS $$
DECLARE c commands; d bigint; x bigint; r recovered; next_phase text;
BEGIN
 SELECT * INTO STRICT c FROM commands WHERE key=k FOR UPDATE;
 IF c.phase NOT IN ('debit','credit','refund') THEN RAISE EXCEPTION 'already terminal'; END IF;
 d:=CASE WHEN c.phase='credit' THEN c.dst ELSE c.src END;
 IF (SELECT version FROM streams WHERE id=d)<>v OR owner_for(d) IS DISTINCT FROM n THEN
   RAISE EXCEPTION 'stale delivery';
 END IF;
 SELECT * INTO STRICT r FROM recovered WHERE depot=d;
 x:=CASE WHEN c.phase='debit' THEN -c.units ELSE c.units END;
 IF accepted IS DISTINCT FROM (r.available+x>=0 AND r.available+x+r.held-
       CASE WHEN c.phase='refund' THEN c.units ELSE 0 END<=120)
    OR balance<>r.available+(CASE WHEN accepted THEN x ELSE 0 END) THEN
   RAISE EXCEPTION 'invalid decision';
 END IF;
 IF NOT accepted THEN
   IF c.phase='refund' THEN RAISE EXCEPTION 'lost escrow'; END IF;
   next_phase:=CASE WHEN c.phase='credit' THEN 'refund' ELSE 'rejected' END;
 ELSE
   PERFORM append_event(n,d,k,c.phase,x,CASE WHEN c.phase='debit' AND c.dst<>0 THEN c.units
       WHEN c.phase='refund' THEN -c.units ELSE 0 END);
   IF c.phase='credit' THEN
     PERFORM append_event(n,c.src,k,'release',0,-c.units);
   END IF;
   next_phase:=CASE WHEN c.phase='debit' AND c.dst<>0 THEN 'credit'
                    WHEN c.phase='refund' THEN 'compensated' ELSE 'done' END;
 END IF;
 UPDATE commands SET phase=next_phase,result=balance,worker=n WHERE key=k;
 IF next_phase IN ('done','rejected','compensated') THEN
   INSERT INTO outbox(key,outcome) VALUES(k,next_phase);
 END IF;
 RETURN next_phase;
END $$;

CREATE FUNCTION tick(n bigint) RETURNS bigint LANGUAGE plpgsql SET search_path FROM CURRENT AS $$
DECLARE item outbox;
BEGIN
 INSERT INTO nodes VALUES(n,clock_timestamp()) ON CONFLICT(id) DO UPDATE SET seen=excluded.seen;
 SELECT * INTO item FROM outbox WHERE NOT delivered ORDER BY key LIMIT 1 FOR UPDATE SKIP LOCKED;
 IF FOUND THEN
   INSERT INTO receipts VALUES(item.key,item.outcome,n) ON CONFLICT DO NOTHING;
   UPDATE outbox SET delivered=true WHERE key=item.key;
 END IF;
 RETURN n;
END $$;
