#!/usr/bin/env bash
# ckad-lab.sh: a 3-node CKAD practice cluster on minikube (1 control plane + 2 workers),
# set up like the real exam: only the `k` alias and completion, and tasks solved on hosts you ssh into.
#
#   bash ckad-lab.sh all        # fresh Ubuntu: install everything, build the cluster, test it, set up exam hosts
#
# Or step by step:
#   bash ckad-lab.sh install    # Docker, kubectl, minikube, helm, podman, yq, ssh server (uses sudo)
#   bash ckad-lab.sh up         # create the cluster: Calico, ingress, metrics, storage, tainted control plane
#   bash ckad-lab.sh selftest   # prove NetworkPolicy, Ingress, storage, metrics and exam hosts work
#   bash ckad-lab.sh hosts      # map the mock-exam hostnames to the Ingress in /etc/hosts (uses sudo)
#   bash ckad-lab.sh sshhosts   # exam hosts: `ssh ckad9013` opens a task shell on this machine
#   bash ckad-lab.sh shell exam|lab   # exam = k + completion only (default); lab = adds $do, $now, kn, vimrc
#   bash ckad-lab.sh preload    # optional: pull every image the mock exams use, once
#   bash ckad-lab.sh stop | start | status | destroy
set -euo pipefail

export PROFILE=${PROFILE:-ckad}
export K8S_VERSION=${K8S_VERSION:-v1.37.0}  # the CKAD exam's version; falls back to "stable" if unavailable
export NODE_CPUS=${NODE_CPUS:-2}            # per node: 3 x 2 = 6 of 8 vCPUs
export NODE_MEM=${NODE_MEM:-12g}            # per node: 3 x 12 = 36 GB
export NODE_DISK=${NODE_DISK:-40g}
export TAINT_CP=${TAINT_CP:-1}              # 1 = control plane takes no workloads, like the exam
LOCAL_PATH_VERSION=v0.0.31
HOSTNAMES="mock.local shop.mock.local admin.mock.local catalog.mock.local legacy.local secure.mock.local myapp.info selftest.local site.local"
IMAGES="nginx:1.16.0 nginx:1.25-alpine nginx:1.26-alpine nginx:1.27-alpine busybox:1.36 \
hashicorp/http-echo:1.0 registry.k8s.io/pause:3.9 registry.k8s.io/hpa-example polinux/stress"
SELF=$(readlink -f "$0")
B_START="# >>> ckad-lab >>>"; B_END="# <<< ckad-lab <<<"

k()   { kubectl --context "$PROFILE" "$@"; }
say() { printf '\n\033[1;34m==> %s\033[0m\n' "$*"; }
ok()  { printf '  \033[32m[PASS]\033[0m %s\n' "$*"; }
bad() { printf '  \033[31m[FAIL]\033[0m %s\n' "$*"; FAILS=$((FAILS + 1)); }
arch_name() { case "$(uname -m)" in x86_64) echo amd64 ;; aarch64|arm64) echo arm64 ;; *) echo unsupported ;; esac; }
apt_install() { sudo DEBIAN_FRONTEND=noninteractive apt-get install -y "$@"; }

[ "$(id -u)" = 0 ] && { echo "Run this as your normal user (with sudo rights), not as root."; exit 1; }

# Docker group membership only applies to new logins; `sg docker` gives it to this run without logging out.
with_docker() {
  docker info >/dev/null 2>&1 && return 0
  if id -nG "$USER" | tr ' ' '\n' | grep -qx docker && [ -z "${CKAD_LAB_SG:-}" ]; then
    export CKAD_LAB_SG=1
    exec sg docker -c "bash '$SELF' $*"
  fi
  echo "Docker isn't usable by $USER. Run 'bash $0 install' first, or log out and in again."; exit 1
}

cmd_install() {
  local ARCH; ARCH=$(arch_name)
  [ "$ARCH" = unsupported ] && { echo "Unsupported CPU: $(uname -m)"; exit 1; }

  say "Base packages"
  sudo apt-get update -y
  apt_install ca-certificates curl wget gnupg lsb-release jq vim bash-completion openssl \
    podman conntrack git man-db openssh-server openssh-client

  say "Docker Engine (Docker's own repository)"
  if ! command -v docker >/dev/null; then
    sudo install -m 0755 -d /etc/apt/keyrings
    curl -fsSL https://download.docker.com/linux/ubuntu/gpg | sudo gpg --dearmor --yes -o /etc/apt/keyrings/docker.gpg
    local CODENAME; CODENAME=$(. /etc/os-release && echo "${VERSION_CODENAME}")
    echo "deb [arch=$(dpkg --print-architecture) signed-by=/etc/apt/keyrings/docker.gpg] https://download.docker.com/linux/ubuntu ${CODENAME} stable" \
      | sudo tee /etc/apt/sources.list.d/docker.list >/dev/null
    if ! sudo apt-get update -y || ! apt-cache policy docker-ce | grep -q 'Candidate: [0-9]'; then
      echo "Docker has no packages for '${CODENAME}' yet; using the 'noble' (24.04) repository instead."
      sudo sed -i "s/ ${CODENAME} / noble /" /etc/apt/sources.list.d/docker.list
      sudo apt-get update -y
    fi
    apt_install docker-ce docker-ce-cli containerd.io docker-buildx-plugin
  fi
  sudo usermod -aG docker "$USER"

  say "kubectl"
  local STABLE KV="$K8S_VERSION"
  STABLE=$(curl -fsSL https://dl.k8s.io/release/stable.txt)
  [ "$KV" = stable ] && KV=$STABLE
  if ! curl -fsSLo /tmp/kubectl "https://dl.k8s.io/release/${KV}/bin/linux/${ARCH}/kubectl"; then
    echo "kubectl $KV not found; installing $STABLE instead."
    curl -fsSLo /tmp/kubectl "https://dl.k8s.io/release/${STABLE}/bin/linux/${ARCH}/kubectl"
  fi
  sudo install -m 0755 /tmp/kubectl /usr/local/bin/kubectl

  say "minikube"
  curl -fsSLo /tmp/minikube "https://github.com/kubernetes/minikube/releases/latest/download/minikube-linux-${ARCH}"
  sudo install -m 0755 /tmp/minikube /usr/local/bin/minikube

  say "Helm 3"
  command -v helm >/dev/null || curl -fsSL https://raw.githubusercontent.com/helm/helm/main/scripts/get-helm-3 | bash

  say "yq (present on the exam's hosts)"
  if ! command -v yq >/dev/null; then
    curl -fsSLo /tmp/yq "https://github.com/mikefarah/yq/releases/latest/download/yq_linux_${ARCH}"
    sudo install -m 0755 /tmp/yq /usr/local/bin/yq
  fi

  say "Kernel limits for multi-node clusters (avoids 'too many open files' in nodes)"
  printf 'fs.inotify.max_user_watches = 524288\nfs.inotify.max_user_instances = 512\n' \
    | sudo tee /etc/sysctl.d/99-ckad-lab.conf >/dev/null
  sudo sysctl --system >/dev/null

  cmd_shell exam
  say "Install done."
}

patch_ingress() {
  say "Ingress controller (IngressClass 'nginx'): allow it on the tainted control plane"
  k -n ingress-nginx patch deploy ingress-nginx-controller --type=json -p \
    '[{"op":"add","path":"/spec/template/spec/tolerations","value":[{"key":"node-role.kubernetes.io/control-plane","operator":"Exists","effect":"NoSchedule"}]}]' >/dev/null
  k -n ingress-nginx rollout status deploy/ingress-nginx-controller --timeout=300s
}

start_cluster() {
  minikube start -p "$PROFILE" --driver=docker --container-runtime=containerd \
    --nodes=3 --cni=calico --cpus="$NODE_CPUS" --memory="$NODE_MEM" --disk-size="$NODE_DISK" \
    --kubernetes-version="$1" --addons=ingress,metrics-server
}

cmd_start() {
  with_docker start
  minikube -p "$PROFILE" start
  kubectl config use-context "$PROFILE" >/dev/null
  patch_ingress
}

cmd_up() {
  with_docker up
  say "Starting minikube profile '$PROFILE': 3 nodes, Calico CNI, containerd, Kubernetes $K8S_VERSION"
  if ! start_cluster "$K8S_VERSION"; then
    [ "$K8S_VERSION" = stable ] && exit 1
    echo "Kubernetes $K8S_VERSION could not be started with this minikube; retrying with 'stable'."
    minikube delete -p "$PROFILE" >/dev/null 2>&1 || true
    start_cluster stable
  fi
  kubectl config use-context "$PROFILE" >/dev/null

  say "Waiting for all nodes and Calico"
  k wait --for=condition=Ready node --all --timeout=300s
  k -n kube-system rollout status ds/calico-node --timeout=300s

  say "Labelling workers"
  for n in $(k get nodes -o name | grep -- '-m0'); do
    k label "$n" node-role.kubernetes.io/worker= --overwrite >/dev/null
  done

  say "Storage: local-path-provisioner as default StorageClass (node-aware, works on multi-node)"
  minikube -p "$PROFILE" addons disable storage-provisioner >/dev/null 2>&1 || true
  minikube -p "$PROFILE" addons disable default-storageclass >/dev/null 2>&1 || true
  k apply -f "https://raw.githubusercontent.com/rancher/local-path-provisioner/${LOCAL_PATH_VERSION}/deploy/local-path-storage.yaml" >/dev/null
  k -n local-path-storage rollout status deploy/local-path-provisioner --timeout=180s
  for sc in $(k get sc -o name); do
    k patch "$sc" -p '{"metadata":{"annotations":{"storageclass.kubernetes.io/is-default-class":"false"}}}' >/dev/null
  done
  k patch sc local-path -p '{"metadata":{"annotations":{"storageclass.kubernetes.io/is-default-class":"true"}}}' >/dev/null

  patch_ingress

  if [ "$TAINT_CP" = 1 ]; then
    say "Tainting the control plane so workloads land on the workers, as in the exam"
    k taint node "$PROFILE" node-role.kubernetes.io/control-plane=:NoSchedule --overwrite >/dev/null
  fi

  say "Cluster ready"
  k get nodes -o wide
}

# exam: what the real exam hosts give you (k alias + completion). lab: adds personal shortcuts for learning.
cmd_shell() {
  local MODE=${1:-exam}
  say "Shell setup: $MODE mode"
  touch ~/.bashrc
  sed -i "/^$B_START\$/,/^$B_END\$/d" ~/.bashrc
  {
    echo "$B_START"
    echo 'source <(kubectl completion bash)'
    echo 'alias k=kubectl'
    echo 'complete -o default -F __start_kubectl k'
    # shellcheck disable=SC2016
    echo 'if [ -n "${CKAD_HOST:-}" ]; then PS1="\[\e[1;33m\]${USER}@${CKAD_HOST}\[\e[0m\]:\w\$ "; fi'
    if [ "$MODE" = lab ]; then
      echo 'export do="--dry-run=client -o yaml"'
      echo 'export now="--force --grace-period 0"'
      echo "alias kn='kubectl config set-context --current --namespace'"
      echo "alias kx='kubectl config use-context'"
    fi
    echo "$B_END"
  } >> ~/.bashrc
  if [ "$MODE" = lab ]; then
    grep -q 'ckad-lab' ~/.vimrc 2>/dev/null || printf '" ckad-lab\nset expandtab tabstop=2 shiftwidth=2 softtabstop=2 autoindent\nset number ruler\nsyntax on\n' >> ~/.vimrc
    echo "  k + completion, plus \$do, \$now, kn, kx and a YAML-friendly ~/.vimrc."
  else
    [ -f ~/.vimrc ] && sed -i '/^" ckad-lab$/,/^syntax on$/d' ~/.vimrc
    echo "  k + completion only, as on the exam's hosts. In vim, type  :set et ts=2 sw=2 sts=2 ai  when you need it."
  fi
  echo "  Open a new terminal, or run: source ~/.bashrc"
}

# Exam hosts: `ssh ckad90NN` opens a login shell on this same machine with the prompt user@ckad90NN,
# so every task can start with ssh and end with exit, as in the real exam.
cmd_sshhosts() {
  say "Exam hosts: ssh ckad9001 ... ckad9099"
  command -v sshd >/dev/null || apt_install openssh-server
  sudo systemctl enable --now ssh >/dev/null 2>&1 || sudo systemctl enable --now ssh.socket >/dev/null 2>&1 || true
  mkdir -p ~/.ssh && chmod 700 ~/.ssh
  [ -f ~/.ssh/id_ed25519 ] || ssh-keygen -q -t ed25519 -N '' -f ~/.ssh/id_ed25519
  touch ~/.ssh/authorized_keys ~/.ssh/config && chmod 600 ~/.ssh/authorized_keys ~/.ssh/config
  grep -qF "$(cat ~/.ssh/id_ed25519.pub)" ~/.ssh/authorized_keys || cat ~/.ssh/id_ed25519.pub >> ~/.ssh/authorized_keys
  sed -i "/^$B_START\$/,/^$B_END\$/d" ~/.ssh/config
  cat >> ~/.ssh/config <<EOF
$B_START
Host ckad90??
  HostName 127.0.0.1
  User $USER
  IdentityFile ~/.ssh/id_ed25519
  StrictHostKeyChecking accept-new
  UserKnownHostsFile ~/.ssh/known_hosts_ckad_lab
  LogLevel ERROR
  RequestTTY yes
  RemoteCommand CKAD_HOST=%n exec bash -l
$B_END
EOF
  if ssh -o BatchMode=yes -o RemoteCommand=none -o RequestTTY=no ckad9001 true 2>/dev/null; then
    echo "  Works. For Task 13:  ssh ckad9013   ...solve...   exit"
  else
    echo "  ssh to ckad9001 failed. Check: sudo systemctl status ssh"
  fi
}

cmd_hosts() {
  local IP; IP=$(minikube -p "$PROFILE" ip)
  say "Mapping mock-exam hostnames to the Ingress at $IP in /etc/hosts"
  sudo sed -i '/# ckad-lab-hosts$/d' /etc/hosts
  echo "$IP $HOSTNAMES # ckad-lab-hosts" | sudo tee -a /etc/hosts >/dev/null
  echo "  Now 'curl http://mock.local/a' works without -H 'Host: ...'"
}

cmd_preload() {
  with_docker preload
  say "Pre-loading images into every node (faster tasks, fewer Docker Hub pulls)"
  for img in $IMAGES; do
    echo "  $img"
    docker pull -q "$img" >/dev/null && minikube -p "$PROFILE" image load "$img" >/dev/null || echo "    (skipped: pull failed)"
  done
}

cmd_selftest() {
  with_docker selftest
  FAILS=0
  local NS=ckad-selftest IP
  say "Self-test"
  [ "$(k get nodes --no-headers | grep -c ' Ready')" = 3 ] && ok "3 nodes Ready ($(k version -o json 2>/dev/null | jq -r '.serverVersion.gitVersion'))" || bad "expected 3 Ready nodes"
  k get sc local-path -o jsonpath='{.metadata.annotations.storageclass\.kubernetes\.io/is-default-class}' | grep -q true \
    && ok "local-path is the default StorageClass" || bad "default StorageClass"
  k get ingressclass nginx >/dev/null 2>&1 && ok "IngressClass nginx exists" || bad "IngressClass nginx missing"

  k create ns $NS --dry-run=client -o yaml | k apply -f - >/dev/null
  k -n $NS run server --image=nginx:1.27-alpine --labels=app=server --port=80 >/dev/null 2>&1 || true
  k -n $NS run client --image=busybox:1.36 -- sleep 600 >/dev/null 2>&1 || true
  k -n $NS expose pod server --port=80 >/dev/null 2>&1 || true
  k -n $NS wait --for=condition=Ready pod/server pod/client --timeout=180s >/dev/null 2>&1 \
    && ok "Test Pods started" || bad "Test Pods did not become Ready"

  k -n $NS exec client -- wget -qO- -T 3 server >/dev/null 2>&1 && ok "Pod-to-Service traffic and DNS" || bad "Pod-to-Service traffic"
  k -n $NS apply -f - >/dev/null <<'EOF'
apiVersion: networking.k8s.io/v1
kind: NetworkPolicy
metadata: {name: deny-server}
spec:
  podSelector: {matchLabels: {app: server}}
  policyTypes: [Ingress]
EOF
  sleep 5
  if k -n $NS exec client -- wget -qO- -T 3 server >/dev/null 2>&1; then bad "NetworkPolicy NOT enforced"; else ok "NetworkPolicy enforced by Calico"; fi
  k -n $NS delete netpol deny-server >/dev/null

  k -n $NS create ingress selftest --class=nginx --rule="selftest.local/*=server:80" >/dev/null 2>&1 || true
  IP=$(minikube -p "$PROFILE" ip)
  local tries=0
  until curl -s -m 3 --resolve "selftest.local:80:$IP" http://selftest.local/ | grep -qi 'welcome to nginx'; do
    tries=$((tries + 1)); [ $tries -ge 20 ] && break; sleep 3
  done
  [ $tries -lt 20 ] && ok "Ingress reachable from this machine at $IP" || bad "Ingress not reachable at $IP"

  k -n $NS apply -f - >/dev/null <<'EOF'
apiVersion: v1
kind: PersistentVolumeClaim
metadata: {name: selftest-pvc}
spec:
  accessModes: [ReadWriteOnce]
  resources: {requests: {storage: 10Mi}}
---
apiVersion: v1
kind: Pod
metadata: {name: pvc-user}
spec:
  containers: [{name: c, image: "busybox:1.36", command: ["sh", "-c", "echo ok > /d/f && sleep 600"], volumeMounts: [{name: v, mountPath: /d}]}]
  volumes: [{name: v, persistentVolumeClaim: {claimName: selftest-pvc}}]
EOF
  k -n $NS wait --for=condition=Ready pod/pvc-user --timeout=180s >/dev/null 2>&1 \
    && ok "Dynamic PVC provisioning" || bad "PVC did not bind or Pod did not start"

  if k -n $NS get pod server -o jsonpath='{.spec.nodeName}' | grep -q -- '-m0'; then ok "Workloads run on workers"; \
  else [ "$TAINT_CP" = 1 ] && bad "Pod landed on the control plane" || ok "Control plane schedulable (TAINT_CP=0)"; fi

  k top nodes >/dev/null 2>&1 && ok "metrics-server (kubectl top)" || echo "  [WAIT] metrics-server needs about a minute after start; rerun selftest"

  if grep -q "^$B_START\$" ~/.ssh/config 2>/dev/null; then
    ssh -o BatchMode=yes -o RemoteCommand=none -o RequestTTY=no ckad9001 kubectl get nodes >/dev/null 2>&1 \
      && ok "Exam host ckad9001 reachable by ssh, kubectl works there" || bad "ssh ckad9001 failed"
  else
    echo "  [SKIP] exam hosts not set up yet: bash $0 sshhosts"
  fi
  for t in yq helm podman; do command -v $t >/dev/null && ok "$t installed" || bad "$t missing"; done

  k delete ns $NS --wait=false >/dev/null
  echo; [ $FAILS = 0 ] && echo "All checks passed." || { echo "$FAILS check(s) failed."; exit 1; }
}

cmd_post() { cmd_up; cmd_sshhosts; cmd_hosts; cmd_selftest; }

case "${1:-}" in
  all)      cmd_install; export CKAD_LAB_SG=1; exec sg docker -c "bash '$SELF' _post" ;;
  _post)    cmd_post
            say "All done. Open a new terminal, then seed the exams:  bash $(dirname "$SELF")/ckad-reset.sh all --reseed" ;;
  install)  cmd_install; echo "Next: bash $0 up" ;;
  up)       cmd_up; echo; echo "Next: bash $0 sshhosts, then hosts, then selftest" ;;
  selftest) cmd_selftest ;;
  hosts)    cmd_hosts ;;
  sshhosts) cmd_sshhosts ;;
  preload)  cmd_preload ;;
  shell)    cmd_shell "${2:-exam}" ;;
  stop)     with_docker stop; minikube -p "$PROFILE" stop ;;
  start)    cmd_start ;;
  status)   with_docker status; minikube -p "$PROFILE" status; k get nodes -o wide ;;
  destroy)  with_docker destroy; minikube -p "$PROFILE" delete; sudo sed -i '/# ckad-lab-hosts$/d' /etc/hosts ;;
  *) sed -n '2,16p' "$0" | sed 's/^# \{0,1\}//'; exit 1 ;;
esac
