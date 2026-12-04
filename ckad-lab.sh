#!/usr/bin/env bash
# ckad-lab.sh (iximiuz branch): turns an iximiuz Labs "Kubernetes Cluster" playground
# (https://labs.iximiuz.com/playgrounds/k8s-omni) into the CKAD practice lab.
# Start the playground with Networking plugin = calico or cilium, then run this on its dev-machine.
#
#   bash ckad-lab.sh all        # tools, cluster add-ons, exam hosts, /etc/hosts and self-test (about 3-5 minutes)
#
# Or step by step:
#   bash ckad-lab.sh tools      # helm, podman, yq, jq ... on the dev-machine (installs only what is missing)
#   bash ckad-lab.sh up         # add-ons: default StorageClass, ingress-nginx, metrics-server; context "ckad"
#   bash ckad-lab.sh sshhosts   # exam hosts: `ssh ckad9013` opens a task shell on this machine
#   bash ckad-lab.sh hosts      # map the mock-exam hostnames to the Ingress in /etc/hosts
#   bash ckad-lab.sh selftest   # prove NetworkPolicy, Ingress, storage, metrics and exam hosts work
#   bash ckad-lab.sh shell exam|lab   # exam = k + completion only (default); lab = adds $do, $now, kn, vimrc
#   bash ckad-lab.sh status
set -euo pipefail

CONTEXT=${CONTEXT:-ckad}                 # the kubeconfig context is renamed to this (Task 67 expects it)
INGRESS_NODE=${INGRESS_NODE:-}           # node that serves ports 80/443; default: the first worker
LOCAL_PATH_VERSION=v0.0.31
INGRESS_NGINX_VERSION=controller-v1.15.1
STATE_DIR=/etc/ckad-lab
HOSTNAMES="mock.local shop.mock.local admin.mock.local catalog.mock.local legacy.local secure.mock.local myapp.info selftest.local site.local"
B_START="# >>> ckad-lab >>>"; B_END="# <<< ckad-lab <<<"
if [ "$(id -u)" = 0 ]; then SUDO=""; else SUDO="sudo"; fi

say()  { printf '\n\033[1;34m==> %s\033[0m\n' "$*"; }
ok()   { printf '  \033[32m[PASS]\033[0m %s\n' "$*"; }
bad()  { printf '  \033[31m[FAIL]\033[0m %s\n' "$*"; FAILS=$((FAILS + 1)); }
warn() { printf '  \033[33m[WARN]\033[0m %s\n' "$*"; }
have() { command -v "$1" >/dev/null 2>&1; }
arch_name() { case "$(uname -m)" in x86_64) echo amd64 ;; aarch64|arm64) echo arm64 ;; *) echo unsupported ;; esac; }

# Use the "ckad" context once it exists, whatever context a task left selected.
k() {
  if kubectl config get-contexts -o name 2>/dev/null | grep -qx "$CONTEXT"; then kubectl --context "$CONTEXT" "$@"
  else kubectl "$@"; fi
}

need_cluster() {
  have kubectl || { echo "kubectl not found. Run this on the playground's dev-machine."; exit 1; }
  k get nodes >/dev/null 2>&1 || { echo "kubectl can't reach the cluster from here. Run this on the playground's dev-machine."; exit 1; }
}

workers() { k get nodes -l '!node-role.kubernetes.io/control-plane' -o jsonpath='{range .items[*]}{.metadata.name}{"\n"}{end}' | sort; }
node_ip() { k get node "$1" -o jsonpath='{.status.addresses[?(@.type=="InternalIP")].address}'; }
cni_name() {
  local ds; ds=$(k get ds -A -o jsonpath='{range .items[*]}{.metadata.name}{"\n"}{end}' 2>/dev/null || true)
  if   echo "$ds" | grep -q '^calico-node';  then echo calico
  elif echo "$ds" | grep -q '^cilium';       then echo cilium
  elif echo "$ds" | grep -q 'flannel';       then echo flannel
  else echo unknown; fi
}
# The node that runs the ingress controller: the one it is pinned to, or the default choice.
ingress_node() {
  local n
  n=$(k -n ingress-nginx get deploy ingress-nginx-controller -o jsonpath='{.spec.template.spec.nodeSelector.kubernetes\.io/hostname}' 2>/dev/null || true)
  [ -n "$n" ] || n=${INGRESS_NODE:-$(workers | head -1)}
  echo "$n"
}
ingress_ip() { node_ip "$(ingress_node)"; }

cmd_tools() {
  say "Tools on the dev-machine (installing only what is missing)"
  local pkgs=() ARCH; ARCH=$(arch_name)
  have jq      || pkgs+=(jq)
  have curl    || pkgs+=(curl)
  have wget    || pkgs+=(wget)
  have git     || pkgs+=(git)
  have vim     || pkgs+=(vim)
  have openssl || pkgs+=(openssl)
  have man     || pkgs+=(man-db)
  have ssh     || pkgs+=(openssh-client)
  have sshd    || [ -x /usr/sbin/sshd ] || pkgs+=(openssh-server)
  have podman  || pkgs+=(podman)
  [ -f /usr/share/bash-completion/bash_completion ] || pkgs+=(bash-completion)
  if [ ${#pkgs[@]} -gt 0 ]; then
    if have apt-get; then
      $SUDO apt-get update -y >/dev/null
      $SUDO env DEBIAN_FRONTEND=noninteractive apt-get install -y "${pkgs[@]}"
    else
      warn "No apt-get here; install these yourself: ${pkgs[*]}"
    fi
  fi
  if ! have helm; then
    echo "  Installing Helm 3"
    curl -fsSL https://raw.githubusercontent.com/helm/helm/main/scripts/get-helm-3 | bash
  fi
  if ! have yq && [ "$ARCH" != unsupported ]; then
    echo "  Installing yq"
    curl -fsSLo /tmp/yq "https://github.com/mikefarah/yq/releases/latest/download/yq_linux_${ARCH}"
    $SUDO install -m 0755 /tmp/yq /usr/local/bin/yq
  fi
  cmd_shell exam
}

# `minikube -p ckad ip` appears in task texts and checks written for the minikube lab.
# This small stand-in answers only that, with the IP of the node that serves the Ingress.
install_ip_shim() {
  local IP; IP=$(ingress_ip)
  $SUDO mkdir -p "$STATE_DIR"
  echo "$IP" | $SUDO tee "$STATE_DIR/ingress-ip" >/dev/null
  if [ -e /usr/local/bin/minikube ] && ! grep -q 'ckad-lab stand-in' /usr/local/bin/minikube 2>/dev/null; then
    warn "A real minikube is installed; leaving it alone. Use $IP where a task says \$(minikube -p ckad ip)."
    return 0
  fi
  $SUDO tee /usr/local/bin/minikube >/dev/null <<'EOF'
#!/usr/bin/env bash
# ckad-lab stand-in: this is NOT minikube. On the iximiuz playground it only answers
# "minikube [-p ckad] ip" with the IP of the node that serves the Ingress, so task texts
# and checks written for the minikube lab work unchanged.
for a in "$@"; do
  if [ "$a" = ip ]; then cat /etc/ckad-lab/ingress-ip; exit 0; fi
done
echo "This is the ckad-lab stand-in for minikube on iximiuz Labs; only 'minikube ip' works here." >&2
exit 1
EOF
  $SUDO chmod 0755 /usr/local/bin/minikube
}

cmd_up() {
  need_cluster
  say "Cluster check"
  k get nodes -o wide
  case "$(cni_name)" in
    calico|cilium) echo "  Networking plugin: $(cni_name) (enforces NetworkPolicy)" ;;
    flannel) warn "Networking plugin is flannel, which does NOT enforce NetworkPolicy."
             warn "Tasks 13, 29, 43 and 59 can't be checked. Restart the playground with calico or cilium." ;;
    *)       warn "Couldn't tell which networking plugin is installed; the self-test will check NetworkPolicy." ;;
  esac

  say "kubeconfig context \"$CONTEXT\""
  if ! kubectl config get-contexts -o name | grep -qx "$CONTEXT"; then
    kubectl config rename-context "$(kubectl config current-context)" "$CONTEXT" >/dev/null \
      || warn "Couldn't rename the context; Task 67 expects one called \"$CONTEXT\"."
  fi
  kubectl config use-context "$CONTEXT" >/dev/null 2>&1 || true

  say "Waiting for all nodes"
  k wait --for=condition=Ready node --all --timeout=300s

  say "Workers labelled, control plane tainted (workloads land on the workers, as in the exam)"
  local n
  for n in $(workers); do k label node "$n" node-role.kubernetes.io/worker= --overwrite >/dev/null; done
  for n in $(k get nodes -l node-role.kubernetes.io/control-plane -o jsonpath='{.items[*].metadata.name}'); do
    k taint node "$n" node-role.kubernetes.io/control-plane=:NoSchedule --overwrite >/dev/null
  done

  say "Storage: local-path-provisioner as the default StorageClass"
  k apply -f "https://raw.githubusercontent.com/rancher/local-path-provisioner/${LOCAL_PATH_VERSION}/deploy/local-path-storage.yaml" >/dev/null
  k -n local-path-storage rollout status deploy/local-path-provisioner --timeout=180s
  local sc
  for sc in $(k get sc -o name); do
    k patch "$sc" -p '{"metadata":{"annotations":{"storageclass.kubernetes.io/is-default-class":"false"}}}' >/dev/null
  done
  k patch sc local-path -p '{"metadata":{"annotations":{"storageclass.kubernetes.io/is-default-class":"true"}}}' >/dev/null

  local INODE; INODE=${INGRESS_NODE:-$(workers | head -1)}
  say "Ingress controller (IngressClass 'nginx') on ports 80/443 of node $INODE"
  if [ "$(k -n ingress-nginx get deploy ingress-nginx-controller -o jsonpath='{.spec.template.spec.hostNetwork}' 2>/dev/null || true)" != true ]; then
    k apply -f "https://raw.githubusercontent.com/kubernetes/ingress-nginx/${INGRESS_NGINX_VERSION}/deploy/static/provider/baremetal/deploy.yaml" >/dev/null
    # Host networking on one node gives the Ingress a fixed address on port 80, like a real load balancer.
    # Recreate, because two controller Pods can't share the node's ports during an update.
    k -n ingress-nginx patch deploy ingress-nginx-controller -p \
      "{\"spec\":{\"strategy\":{\"type\":\"Recreate\",\"rollingUpdate\":null},\"template\":{\"spec\":{\"hostNetwork\":true,\"dnsPolicy\":\"ClusterFirstWithHostNet\",\"nodeSelector\":{\"kubernetes.io/hostname\":\"$INODE\"}}}}}" >/dev/null
  fi
  k -n ingress-nginx rollout status deploy/ingress-nginx-controller --timeout=300s
  k -n ingress-nginx wait --for=condition=complete job --all --timeout=180s >/dev/null 2>&1 || true

  say "metrics-server (kubectl top)"
  if ! k -n kube-system get deploy metrics-server >/dev/null 2>&1; then
    k apply -f https://github.com/kubernetes-sigs/metrics-server/releases/latest/download/components.yaml >/dev/null
    # kubeadm kubelets serve self-signed certificates, so metrics-server must not verify them.
    k -n kube-system patch deploy metrics-server --type=json -p \
      '[{"op":"add","path":"/spec/template/spec/containers/0/args/-","value":"--kubelet-insecure-tls"}]' >/dev/null
  fi
  k -n kube-system rollout status deploy/metrics-server --timeout=180s

  install_ip_shim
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
    if [ -f ~/.vimrc ]; then sed -i '/^" ckad-lab$/,/^syntax on$/d' ~/.vimrc; fi
    echo "  k + completion only, as on the exam's hosts. In vim, type  :set et ts=2 sw=2 sts=2 ai  when you need it."
  fi
  echo "  Open a new terminal, or run: source ~/.bashrc"
}

# Exam hosts: `ssh ckad90NN` opens a login shell on this same machine with the prompt user@ckad90NN,
# so every task can start with ssh and end with exit, as in the real exam.
cmd_sshhosts() {
  say "Exam hosts: ssh ckad9001 ... ckad9099"
  $SUDO systemctl enable --now ssh >/dev/null 2>&1 || $SUDO systemctl enable --now ssh.socket >/dev/null 2>&1 \
    || $SUDO systemctl enable --now sshd >/dev/null 2>&1 || true
  mkdir -p ~/.ssh && chmod 700 ~/.ssh
  [ -f ~/.ssh/id_ed25519 ] || ssh-keygen -q -t ed25519 -N '' -f ~/.ssh/id_ed25519
  touch ~/.ssh/authorized_keys ~/.ssh/config && chmod 600 ~/.ssh/authorized_keys ~/.ssh/config
  grep -qF "$(cat ~/.ssh/id_ed25519.pub)" ~/.ssh/authorized_keys || cat ~/.ssh/id_ed25519.pub >> ~/.ssh/authorized_keys
  sed -i "/^$B_START\$/,/^$B_END\$/d" ~/.ssh/config
  cat >> ~/.ssh/config <<EOF
$B_START
Host ckad90??
  HostName 127.0.0.1
  User $(id -un)
  IdentityFile ~/.ssh/id_ed25519
  StrictHostKeyChecking accept-new
  UserKnownHostsFile ~/.ssh/known_hosts_ckad_lab
  LogLevel ERROR
  RequestTTY yes
  RemoteCommand CKAD_HOST=%n exec bash -l
$B_END
EOF
  if ssh -o BatchMode=yes -o ConnectTimeout=5 -o RemoteCommand=none -o RequestTTY=no ckad9001 true 2>/dev/null; then
    echo "  Works. For Task 13:  ssh ckad9013   ...solve...   exit"
  else
    warn "ssh to ckad9001 failed (is an SSH server running on this machine?). You can still solve tasks without it."
  fi
}

cmd_hosts() {
  need_cluster
  local IP; IP=$(ingress_ip)
  [ -n "$IP" ] || { echo "Couldn't find the Ingress node's IP. Run: bash $0 up"; exit 1; }
  say "Mapping mock-exam hostnames to the Ingress at $IP ($(ingress_node)) in /etc/hosts"
  $SUDO sed -i '/# ckad-lab-hosts$/d' /etc/hosts
  echo "$IP $HOSTNAMES # ckad-lab-hosts" | $SUDO tee -a /etc/hosts >/dev/null
  install_ip_shim
  echo "  Now 'curl http://mock.local/a' works without -H 'Host: ...'"
}

cmd_selftest() {
  need_cluster
  FAILS=0
  local NS=ckad-selftest IP TOTAL NODE
  say "Self-test"
  TOTAL=$(k get nodes --no-headers | wc -l)
  [ "$(k get nodes --no-headers | grep -c ' Ready')" = "$TOTAL" ] \
    && ok "$TOTAL nodes Ready ($(k version -o json 2>/dev/null | jq -r '.serverVersion.gitVersion'), CNI: $(cni_name))" || bad "not all nodes are Ready"
  k get sc local-path -o jsonpath='{.metadata.annotations.storageclass\.kubernetes\.io/is-default-class}' 2>/dev/null | grep -q true \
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
  if k -n $NS exec client -- wget -qO- -T 3 server >/dev/null 2>&1; then
    bad "NetworkPolicy NOT enforced: restart the playground with Networking plugin calico or cilium"
  else ok "NetworkPolicy enforced"; fi
  k -n $NS delete netpol deny-server >/dev/null

  k -n $NS create ingress selftest --class=nginx --rule="selftest.local/*=server:80" >/dev/null 2>&1 || true
  IP=$(ingress_ip)
  local tries=0
  until curl -s -m 3 --resolve "selftest.local:80:$IP" http://selftest.local/ | grep -qi 'welcome to nginx'; do
    tries=$((tries + 1)); [ $tries -ge 20 ] && break; sleep 3
  done
  [ $tries -lt 20 ] && ok "Ingress reachable from this machine at $IP" || bad "Ingress not reachable at $IP"
  [ "$(minikube -p ckad ip 2>/dev/null || true)" = "$IP" ] && ok "\$(minikube -p ckad ip) answers $IP, as the task texts expect" \
    || bad "the 'minikube ip' stand-in is missing: bash $0 hosts"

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

  NODE=$(k -n $NS get pod server -o jsonpath='{.spec.nodeName}' 2>/dev/null || true)
  if [ -n "$NODE" ] && ! k get node "$NODE" -o jsonpath='{.metadata.labels}' | grep -q 'node-role.kubernetes.io/control-plane'; then
    ok "Workloads run on workers ($NODE)"
  else bad "the test Pod landed on the control plane"; fi

  k top nodes >/dev/null 2>&1 && ok "metrics-server (kubectl top)" || echo "  [WAIT] metrics-server needs about a minute after start; rerun selftest"

  if grep -q "^$B_START\$" ~/.ssh/config 2>/dev/null; then
    ssh -o BatchMode=yes -o ConnectTimeout=5 -o RemoteCommand=none -o RequestTTY=no ckad9001 true >/dev/null 2>&1 \
      && ok "Exam host ckad9001 reachable by ssh" || bad "ssh ckad9001 failed: bash $0 sshhosts"
  else
    echo "  [SKIP] exam hosts not set up yet: bash $0 sshhosts"
  fi
  local t
  for t in helm yq jq; do have $t && ok "$t installed" || bad "$t missing: bash $0 tools"; done
  if have podman || have docker; then ok "podman or docker installed"; else bad "podman missing: bash $0 tools"; fi

  k delete ns $NS --wait=false >/dev/null
  echo
  if [ $FAILS = 0 ]; then echo "All checks passed."; else echo "$FAILS check(s) failed."; exit 1; fi
}

cmd_status() {
  need_cluster
  k get nodes -o wide
  echo
  echo "Context: $(kubectl config current-context)   CNI: $(cni_name)   Ingress: $(ingress_ip) ($(ingress_node))"
}

case "${1:-}" in
  all)      cmd_tools; cmd_up; cmd_sshhosts; cmd_hosts; cmd_selftest
            say "All done. Run 'source ~/.bashrc', then seed one exam, for example:  bash $(dirname "$(readlink -f "$0")")/ckad-reset.sh A --reseed" ;;
  tools)    cmd_tools ;;
  up)       cmd_up; echo; echo "Next: bash $0 sshhosts, then hosts, then selftest" ;;
  selftest) cmd_selftest ;;
  hosts)    cmd_hosts ;;
  sshhosts) cmd_sshhosts ;;
  shell)    cmd_shell "${2:-exam}" ;;
  status)   cmd_status ;;
  *) sed -n '2,16p' "$0" | sed 's/^# \{0,1\}//'; exit 1 ;;
esac
