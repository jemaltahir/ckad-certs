#!/usr/bin/env bash
# ckad-mock-seed-d.sh: creates everything Mock Exam D (Tasks 46-60) expects.
set -euo pipefail
M=~/ckad-mock-d
DO="--dry-run=client -o yaml"
ap() { kubectl apply -f - >/dev/null; }
mkdir -p $M/tls

for ns in d-secret d-rbac d-pull d-probe d-debug d-deploy d-sec d-meta d-svc d-storage d-netpol d-tools d-tls; do
  kubectl create ns $ns $DO | ap
done
kubectl label ns d-tools team=tools --overwrite >/dev/null

# Task 46: hard-coded credentials
ap <<'EOF'
apiVersion: apps/v1
kind: Deployment
metadata: {name: api-server, namespace: d-secret}
spec:
  replicas: 1
  selector: {matchLabels: {app: api-server}}
  template:
    metadata: {labels: {app: api-server}}
    spec:
      containers:
      - name: app
        image: busybox:1.36
        command: ["sleep", "3600"]
        env:
        - {name: DB_USER, value: admin}
        - {name: DB_PASS, value: "S3cret!pw"}
EOF

# Task 47: Pod whose logs report missing permissions
ap <<'EOF'
apiVersion: v1
kind: Pod
metadata: {name: log-collector, namespace: d-rbac}
spec:
  containers:
  - name: collector
    image: busybox:1.36
    command:
    - sh
    - -c
    - |
      while true; do
        echo 'Error from server (Forbidden): secrets is forbidden: User "system:serviceaccount:d-rbac:default" cannot list resource "secrets" in API group "" in the namespace "d-rbac"'
        echo 'Error from server (Forbidden): deployments.apps is forbidden: User "system:serviceaccount:d-rbac:default" cannot watch resource "deployments" in API group "apps" in the namespace "d-rbac"'
        sleep 10
      done
EOF

# Task 48: several ServiceAccounts, Roles and bindings; only one fits
for sa in metrics-sa legacy-sa ops-sa; do kubectl -n d-rbac create sa $sa $DO | ap; done
kubectl -n d-rbac create role pod-admin --verb='*' --resource=pods $DO | ap
kubectl -n d-rbac create role cm-read --verb=get,list,watch --resource=configmaps $DO | ap
kubectl -n d-rbac create role secret-read --verb=get --resource=secrets $DO | ap
kubectl -n d-rbac create rolebinding rb-one --role=pod-admin --serviceaccount=d-rbac:metrics-sa $DO | ap
kubectl -n d-rbac create rolebinding rb-two --role=cm-read --serviceaccount=d-rbac:ops-sa $DO | ap
kubectl -n d-rbac create rolebinding rb-three --role=secret-read --serviceaccount=d-rbac:legacy-sa $DO | ap
ap <<'EOF'
apiVersion: v1
kind: Pod
metadata: {name: config-watcher, namespace: d-rbac, labels: {app: config-watcher}}
spec:
  serviceAccountName: metrics-sa
  containers: [{name: watcher, image: "busybox:1.36", command: ["sleep", "3600"]}]
EOF

# Task 51: slow starter killed by its liveness probe
ap <<'EOF'
apiVersion: apps/v1
kind: Deployment
metadata: {name: slow-app, namespace: d-probe}
spec:
  replicas: 1
  selector: {matchLabels: {app: slow-app}}
  template:
    metadata: {labels: {app: slow-app}}
    spec:
      containers:
      - name: app
        image: busybox:1.36
        command: ["sh", "-c", "sleep 40; touch /tmp/ready; sleep 3600"]
        livenessProbe:
          exec: {command: ["cat", "/tmp/ready"]}
          periodSeconds: 5
          failureThreshold: 3
EOF

# Task 52: one Pending, one ImagePullBackOff
ap <<'EOF'
apiVersion: apps/v1
kind: Deployment
metadata: {name: hungry, namespace: d-debug}
spec:
  replicas: 1
  selector: {matchLabels: {app: hungry}}
  template:
    metadata: {labels: {app: hungry}}
    spec:
      containers:
      - name: web
        image: nginx:1.27-alpine
        resources:
          requests: {memory: 64Gi}
---
apiVersion: apps/v1
kind: Deployment
metadata: {name: typo, namespace: d-debug}
spec:
  replicas: 1
  selector: {matchLabels: {app: typo}}
  template:
    metadata: {labels: {app: typo}}
    spec:
      containers: [{name: web, image: "nginx:1.27-alpne"}]
EOF

# Task 53: RollingUpdate Deployment to switch to Recreate
kubectl -n d-deploy create deploy legacy-db --image=busybox:1.36 --replicas=3 $DO -- sleep 3600 | ap

# Task 56: inputs for a projected volume
kubectl -n d-meta create secret generic app-secret --from-literal=token=tk-12345 $DO | ap
kubectl -n d-meta create configmap app-config --from-literal=mode=blue $DO | ap

# Task 57: Pods for a headless Service
kubectl -n d-svc create deploy peers --image=nginx:1.27-alpine --replicas=3 $DO | ap

# Task 59: target, allowed client, and two clients that must be blocked
kubectl -n d-netpol run api --image=nginx:1.27-alpine --labels=app=api --port=80 $DO | ap
kubectl -n d-netpol run local --image=busybox:1.36 --labels=app=tester $DO -- sleep 3600 | ap
kubectl -n d-tools run tester --image=busybox:1.36 --labels=app=tester $DO -- sleep 3600 | ap
kubectl -n d-tools run intruder --image=busybox:1.36 --labels=app=intruder $DO -- sleep 3600 | ap
kubectl -n d-netpol wait --for=condition=Ready pod/api --timeout=120s >/dev/null
kubectl -n d-netpol expose pod api --name=api-svc --port=80 $DO | ap

# Task 60: certificate files + backend
if command -v openssl >/dev/null; then
  [ -f $M/tls/tls.crt ] || openssl req -x509 -nodes -newkey rsa:2048 -days 365 \
    -keyout $M/tls/tls.key -out $M/tls/tls.crt -subj "/CN=secure.mock.local" \
    -addext "subjectAltName=DNS:secure.mock.local" 2>/dev/null
else
  echo "openssl not found: skipping Task 60 certificate"
fi
kubectl -n d-tls create deploy secure-web --image=hashicorp/http-echo:1.0 $DO \
  -- /http-echo -text=secure -listen=:8080 | ap
kubectl -n d-tls expose deploy secure-web --port=80 --target-port=8080 $DO | ap

echo "Seed D complete. Files are in $M"
