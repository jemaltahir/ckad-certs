#!/usr/bin/env bash
# ckad-mock-seed-e.sh: creates everything Mock Exam E (Tasks 61-70) expects.
# Built for the 3-node ckad-lab cluster (nodes ckad, ckad-m02, ckad-m03).
set -euo pipefail
M=~/ckad-mock-e
DO="--dry-run=client -o yaml"
ap() { kubectl apply -f - >/dev/null; }
mkdir -p $M

for ns in e-birds e-store e-helm e-ds e-hpa e-ctx e-mem e-init e-job; do
  kubectl create ns $ns $DO | ap
done

# Task 62: five Pods with inconsistent labels
i=0
for l in type=sparrow type=eagle color=red tier=bird type=allbirds; do
  i=$((i + 1))
  kubectl -n e-birds run bird-$i --image=nginx:1.27-alpine --labels=$l --port=80 $DO | ap
done

# Task 67: a context that points nowhere
kubectl config set-context ckad-broken --cluster=does-not-exist --user=nobody >/dev/null

# Task 68: a Deployment that needs more memory than its limit
ap <<'EOF'
apiVersion: apps/v1
kind: Deployment
metadata: {name: memhog, namespace: e-mem}
spec:
  replicas: 1
  selector: {matchLabels: {app: memhog}}
  template:
    metadata: {labels: {app: memhog}}
    spec:
      containers:
      - name: stress
        image: polinux/stress
        command: ["stress"]
        args: ["--vm", "1", "--vm-bytes", "250M", "--vm-hang", "1"]
        resources:
          requests: {memory: 64Mi}
          limits: {memory: 128Mi}
EOF

# Task 69: a database without a Service, and a Pod waiting for one
kubectl -n e-init create deploy db --image=nginx:1.27-alpine --port=80 $DO | ap
ap <<'EOF'
apiVersion: v1
kind: Pod
metadata: {name: waiter, namespace: e-init}
spec:
  initContainers:
  - name: wait-for-db
    image: busybox:1.36
    command: ["sh", "-c", "until nslookup db-svc.e-init.svc.cluster.local; do echo waiting for db-svc; sleep 2; done"]
  containers:
  - name: app
    image: busybox:1.36
    command: ["sh", "-c", "wget -qO- db-svc && sleep 3600"]
EOF

# Task 70: a Job that fails on a typo
ap <<'EOF'
apiVersion: batch/v1
kind: Job
metadata: {name: flaky, namespace: e-job}
spec:
  backoffLimit: 2
  template:
    spec:
      restartPolicy: Never
      containers:
      - name: worker
        image: busybox:1.36
        env: [{name: MODE, value: bacth}]
        command: ["sh", "-c", "echo processing; [ \"$MODE\" = batch ] || { echo \"ERROR: MODE must be batch, got: $MODE\"; exit 2; }; echo done"]
EOF

echo "Seed E complete."
