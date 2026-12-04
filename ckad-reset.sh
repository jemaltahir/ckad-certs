#!/usr/bin/env bash
# ckad-reset.sh: wipe one mock exam's resources and files; optionally reseed it.
#   bash ckad-reset.sh A|C|D|E|F|all             # reset only (A also covers Exam B)
#   bash ckad-reset.sh A|C|D|E|F|all --reseed    # reset, then run the matching seed script
set -uo pipefail
DIR=$(cd "$(dirname "$0")" && pwd)
SEEDS="$DIR/seeds"

# Delete one entry of a host directory on every node, through a short-lived Pod per node.
# Works on any cluster, with no ssh to the nodes.   clean_hostpath <host-dir> <entry>
clean_hostpath() {
  local n i=0
  for n in $(kubectl get nodes -o jsonpath='{.items[*].metadata.name}'); do
    i=$((i + 1))
    kubectl apply -f - >/dev/null 2>&1 <<EOF || true
apiVersion: v1
kind: Pod
metadata: {name: ckad-clean-$i, namespace: default, labels: {app: ckad-clean}}
spec:
  nodeName: $n
  restartPolicy: Never
  tolerations: [{operator: Exists}]
  containers:
  - name: clean
    image: busybox:1.36
    command: ["rm", "-rf", "/host/$2"]
    volumeMounts: [{name: host, mountPath: /host}]
  volumes: [{name: host, hostPath: {path: $1}}]
EOF
  done
  kubectl -n default wait --for=jsonpath='{.status.phase}'=Succeeded pod -l app=ckad-clean --timeout=90s >/dev/null 2>&1 || true
  kubectl -n default delete pod -l app=ckad-clean --ignore-not-found >/dev/null 2>&1 || true
}

reset_ab() {
  kubectl delete ns mars venus helm-ns jupiter saturn quota-ns netpol web-ing orbit \
    pluto mercury prod-kz legacy metrics-ns neptune netpol-b --ignore-not-found
  kubectl delete crd backups.ops.mock.io --ignore-not-found
  rm -rf ~/ckad-mock
  podman rmi -f localhost/mock-app:v1 >/dev/null 2>&1 || true
}
reset_c() {
  kubectl delete ns c-deploy c-config c-rbac c-quota c-sec c-cron c-canary c-ingress \
    c-netpol c-svc c-legacy --ignore-not-found
  rm -rf ~/ckad-mock-c
  podman rmi -f localhost/reporter:2.0 >/dev/null 2>&1 || true
}
reset_d() {
  kubectl delete ns d-secret d-rbac d-pull d-probe d-debug d-deploy d-sec d-meta d-svc \
    d-storage d-netpol d-tools d-tls --ignore-not-found
  kubectl delete pv d-pv --ignore-not-found
  kubectl delete clusterrolebinding node-viewer-binding --ignore-not-found
  kubectl delete clusterrole node-reader --ignore-not-found
  rm -rf ~/ckad-mock-d
}
reset_e() {
  kubectl delete ns e-birds e-store e-helm e-ds e-hpa e-ctx e-mem e-init e-job --ignore-not-found
  kubectl config delete-context e-dev >/dev/null 2>&1 || true
  kubectl config delete-context ckad-broken >/dev/null 2>&1 || true
  kubectl config use-context ckad >/dev/null 2>&1 || true
  clean_hostpath /mnt e-store
  helm repo remove podinfo >/dev/null 2>&1 || true
  rm -rf ~/ckad-mock-e
}
reset_f() {
  kubectl delete ns f-life f-cols f-storage f-crd f-cpu f-helm --ignore-not-found
  kubectl delete sc fast-local --ignore-not-found
  kubectl delete crd webapps.training.mock.io --ignore-not-found
  for t in podman docker; do
    command -v $t >/dev/null || continue
    $t rm -f web-local >/dev/null 2>&1 || true
    $t rmi -f localhost/goapp:1.0 localhost/inspect-me:1.0 >/dev/null 2>&1 || true
  done
  rm -rf ~/ckad-mock-f
}
seed() { echo "==> Seeding with $1"; bash "$SEEDS/$1" || { echo "Seed $1 failed"; exit 1; }; }

EXAM=${1:-}; RESEED=${2:-}
case "$EXAM" in
  A|a|B|b) reset_ab; [ "$RESEED" = --reseed ] && seed ckad-mock-seed.sh ;;
  C|c)     reset_c;  [ "$RESEED" = --reseed ] && seed ckad-mock-seed-c.sh ;;
  D|d)     reset_d;  [ "$RESEED" = --reseed ] && seed ckad-mock-seed-d.sh ;;
  E|e)     reset_e;  [ "$RESEED" = --reseed ] && seed ckad-mock-seed-e.sh ;;
  F|f)     reset_f;  [ "$RESEED" = --reseed ] && seed ckad-mock-seed-f.sh ;;
  all)     reset_ab; reset_c; reset_d; reset_e; reset_f
           if [ "$RESEED" = --reseed ]; then
             for s in ckad-mock-seed.sh ckad-mock-seed-c.sh ckad-mock-seed-d.sh ckad-mock-seed-e.sh ckad-mock-seed-f.sh; do seed $s; done
           fi ;;
  *) sed -n '2,4p' "$0" | sed 's/^# \{0,1\}//'; exit 1 ;;
esac
echo "Done."
