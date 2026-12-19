#!/usr/bin/env bash
# Can a hosted runner boot a desktop guest with a real greeter under KVM, and how long does it take?
set -uo pipefail
mkdir -p shots
sudo apt-get update -qq
sudo apt-get install -y -qq --no-install-recommends qemu-system-x86 qemu-utils cloud-image-utils imagemagick >/dev/null
sudo chmod 666 /dev/kvm
t0=$(date +%s)
el() { echo "$(($(date +%s) - t0)) s"; }
curl -fsSL -o /tmp/base.img https://cloud-images.ubuntu.com/releases/26.04/release/ubuntu-26.04-server-cloudimg-amd64.img ||
  curl -fsSL -o /tmp/base.img https://cloud-images.ubuntu.com/resolute/current/resolute-server-cloudimg-amd64.img
echo "image: $(du -h /tmp/base.img | cut -f1) after $(el)"
qemu-img create -q -f qcow2 -b /tmp/base.img -F qcow2 /tmp/guest.qcow2 30G
cat >/tmp/user-data <<'UD'
#cloud-config
password: throwaway
chpasswd: {expire: false}
runcmd:
  - [sh, -c, 'echo "PROBE boot: uptime $(cut -d" " -f1 /proc/uptime) s, $(nproc) cpus" > /dev/ttyS0']
  - [sh, -c, 'S=$(date +%s); apt-get update -qq >/dev/null 2>&1; DEBIAN_FRONTEND=noninteractive apt-get install -y -qq gdm3 gnome-session gnome-shell gnome-keyring libpam-gnome-keyring gnome-terminal >/dev/null 2>&1; echo "PROBE install: exit $? in $(( $(date +%s) - S )) s, $(dpkg -l | grep -c ^ii) packages" > /dev/ttyS0']
  - [sh, -c, 'systemctl start gdm3; sleep 2; echo "PROBE gdm: $(systemctl is-active gdm3)" > /dev/ttyS0']
UD
cloud-localds /tmp/seed.iso /tmp/user-data
qemu-system-x86_64 -accel kvm -cpu host -smp 4 -m 8192 -display none -vga virtio \
  -serial file:/tmp/serial.log -qmp unix:/tmp/qmp.sock,server,nowait \
  -drive file=/tmp/guest.qcow2,if=virtio -drive file=/tmp/seed.iso,if=virtio,format=raw \
  -nic user,model=virtio-net-pci -daemonize
echo "qemu started after $(el)"
for _ in $(seq 1 540); do grep -q "PROBE gdm" /tmp/serial.log 2>/dev/null && break; sleep 2; done
grep -a "PROBE" /tmp/serial.log || { echo "no PROBE lines; serial tail:"; tail -c 1500 /tmp/serial.log; }
echo "greeter marker after $(el)"
cat >/tmp/qmp.py <<'PY'
import json, socket, sys, time
s = socket.socket(socket.AF_UNIX); s.connect("/tmp/qmp.sock"); f = s.makefile("rw")
f.readline()
def cmd(c, **a):
    f.write(json.dumps({"execute": c, "arguments": a}) + "\n"); f.flush()
    while True:
        r = json.loads(f.readline())
        if "return" in r or "error" in r:
            return r
cmd("qmp_capabilities")
def key(*q):
    cmd("send-key", keys=[{"type": "qcode", "data": k} for k in q]); time.sleep(0.15)
for a in sys.argv[1:]:
    if a.startswith("shot:"): print(a, cmd("screendump", filename=a[5:]))
    elif a.startswith("type:"):
        for ch in a[5:]: key(ch)
    elif a.startswith("key:"): key(*a[4:].split("+"))
    elif a.startswith("sleep:"): time.sleep(float(a[6:]))
PY
sleep 40
python3 /tmp/qmp.py shot:/tmp/1-greeter.ppm
# L6 shape: pick the user, type the password at the greeter with hardware key events, Enter.
python3 /tmp/qmp.py key:ret sleep:3 shot:/tmp/2-password.ppm type:throwaway key:ret sleep:45 shot:/tmp/3-session.ppm
for n in 1-greeter 2-password 3-session; do convert "/tmp/$n.ppm" "shots/kvm-$n.png" 2>&1 || true; done
echo "done after $(el)"
grep -a "PROBE" /tmp/serial.log
