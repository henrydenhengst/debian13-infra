#!/bin/bash
# FreeBoot - Ansible first-boot provisioning
# Draait eenmalig via systemd na de eerste boot.
# Logt naar /var/log/first-boot-ansible.log.
exec > >(tee -a /var/log/first-boot-ansible.log) 2>&1
echo "=== FreeBoot first-boot Ansible gestart op $(date) ==="

# Wacht tot netwerk écht up is (max 120s).
for i in $(seq 1 120); do
    if ping -c1 -W1 1.1.1.1 >/dev/null 2>&1; then
        echo "Netwerk OK na ${i}s"
        break
    fi
    sleep 1
done

cd /root || exit 1

if ansible-pull --verbose \
        --url https://github.com/henrydenhengst/debian13-infra.git \
        -C main \
        -i localhost, \
        -e desktop_user=freeboot \
        -e ansible_is_chroot=false \
        local.yml; then
    echo "=== Ansible-pull GESLAAGD op $(date) ==="
    touch /var/lib/first-boot-ansible.done
    systemctl disable first-boot-ansible.service
else
    echo "=== Ansible-pull MISLUKT op $(date) ==="
    echo "Service blijft enabled; wordt bij volgende boot opnieuw geprobeerd."
    echo "Handmatig: systemctl restart first-boot-ansible.service"
    exit 1
fi