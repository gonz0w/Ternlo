FROM erlang@sha256:750997bf21a2fd5d619fc739c7ef4655d6294754da862793b802715dbddc566d
WORKDIR /srv
COPY ebin/ ebin/
COPY sql/ sql/
COPY web.json start.sh ./
USER 65532:65532
ENV HOME=/tmp ERL_CRASH_DUMP=/dev/null
STOPSIGNAL SIGTERM
ENTRYPOINT ["/bin/sh", "/srv/start.sh"]
