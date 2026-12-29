FROM erlang@sha256:750997bf21a2fd5d619fc739c7ef4655d6294754da862793b802715dbddc566d
ENV DEBIAN_FRONTEND=noninteractive
RUN apt-get update && apt-get install -y --no-install-recommends \
    initramfs-tools busybox linux-image-cloud-arm64 iproute2 ethtool e2fsprogs \
    openssh-server patroni python3-etcd etcd-server etcd-client postgresql-17 haproxy \
    && rm -rf /var/lib/apt/lists/* /etc/ssh/ssh_host_* && pg_dropcluster 17 main \
    && useradd -m service && mkdir /seed /srv/app && chmod 700 /seed
COPY init /boot-host
RUN chmod 755 /boot-host && cp /boot/vmlinuz-* /kernel && cp /boot/initrd.img-* /ramdisk
